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

.PARAMETER Diagnose
    Started by Setup's "Diagnose this PC now" (start.pyw --diagnose): once
    the server answers, start the whole diagnosis (Start-Diagnosis) by
    itself and open the Test center to watch it; at its end the health
    summary opens. A PC Doctor that is already running is asked to do it.

.PARAMETER Workup
    Used by the "Full bench workup" only: run these steps of the workup one
    after another in this (administrator, hidden) process, for example
    "check,disk:C:1024,network:120,cpu:300:temps,memory:Quick", then end.
    Nothing else of the launcher starts.

.PARAMETER BenchJob
    With -Workup: the workup's job folder in the Test center's bench folder.
    Each step writes its live progress there (progress-<step>.json) and
    stops early when the stop file there appears.
#>
[CmdletBinding()]
param(
    [switch]$Background,
    [switch]$Check,
    [switch]$Diagnose,
    [string]$Workup = '',
    [string]$BenchJob = ''
)

$ErrorActionPreference = 'Stop'
if ($Workup) {
    # The workup's administrator window (Invoke-WorkupRunner below): as in
    # the collector, modules load only from Windows' own folder and Program
    # Files, set before anything can load one.
    $env:PSModulePath = [Environment]::SystemDirectory + '\WindowsPowerShell\v1.0\Modules;' + [Environment]::GetFolderPath('ProgramFiles') + '\WindowsPowerShell\Modules'
}
$bundle = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$python = Join-Path $bundle 'python\python.exe'
$pythonw = Join-Path $bundle 'python\pythonw.exe'
$startPyw = Join-Path $PSScriptRoot 'start.pyw'
$iconFile = Join-Path $PSScriptRoot 'pcdoctor.ico'
$tesseractDir = Join-Path $bundle 'tesseract'
$versionFile = Join-Path $bundle 'VERSION.txt'
# Put there by PC Doctor's Setup (launcher\installer): this copy is installed,
# so Setup made its Start menu and desktop shortcuts and its uninstaller
# removes it. A copy unzipped by hand has no such file.
$installedMarker = Join-Path $bundle 'INSTALLED.txt'

# ---------------------------------------------------------------- full workup (steps)

# "Full bench workup" (the window's button, Start-Workup below) runs several
# tests one after another without anyone at the PC. Each test asks Windows
# for administrator rights on its own, so one by one Windows would ask again
# before every step, long after the technician has walked away. Instead the
# window starts this same script once as administrator with -Workup (hidden,
# like every test), and it runs each step's collector script in turn in that
# one process: Windows asks once, at the start. The window (not elevated)
# uploads each result zip as it appears, as for the buttons, and opens
# nothing from the administrator side.
# The two talk through two files in the collector's runs folder: a stop file
# the window writes (only ever read here, to start no further step) and a
# state file written here (read there, only the words below). A third, the
# lock file, is held open here while the steps run, so the window starts no
# second workup beside one still running from before PC Doctor last quit.
$workupRuns = Join-Path $bundle 'app\collector\runs'
$workupStopFile = Join-Path $workupRuns 'workup-stop.txt'
$workupStateFile = Join-Path $workupRuns 'workup-state.txt'
$workupLockFile = Join-Path $workupRuns 'workup-lock.txt'

$script:progressScripts = @{}

function Test-ScriptTakesProgress([string]$Path) {
    # Whether a collector script takes -ProgressJson and -StopFile (the
    # Test center's live progress and Stop). A copy of the collector from
    # before them gets neither: its test still runs, without live numbers.
    if ($script:progressScripts.ContainsKey($Path)) { return $script:progressScripts[$Path] }
    $takes = $false
    try {
        $text = [System.IO.File]::ReadAllText($Path)
        $takes = ($text -cmatch '\[string\]\$ProgressJson\b') -and ($text -cmatch '\[string\]\$StopFile\b')
    } catch { $takes = $false }
    $script:progressScripts[$Path] = $takes
    return $takes
}

function Test-BenchJobFolder([string]$Path) {
    # A Test center job folder as the launcher makes it: an existing folder
    # (not a link) named by a job id, under a folder named jobs.
    if (-not $Path -or -not [System.IO.Path]::IsPathRooted($Path)) { return $false }
    if ((Split-Path -Leaf $Path) -cnotmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z') { return $false }
    if ((Split-Path -Leaf (Split-Path -Parent $Path)) -ne 'jobs') { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or -not $item.PSIsContainer) { return $false }
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
    return $true
}

function ConvertFrom-WorkupPlan([string]$Plan) {
    # The steps of a workup plan, in order: a comma-separated list made by
    # Get-WorkupPlan. The administrator window runs only what this returns,
    # so anything else throws: only these five scripts, with these arguments.
    # minutes: the estimate shown before it starts, from a real workup on a
    # Ryzen 9800X3D with 32 GB DDR5 (check 10 s, disk 1 GB 65 s, network and
    # CPU their time plus seconds, memory Quick 3 minutes plus setup) with a
    # margin for slower PCs; limit: when the window gives up waiting for its
    # result (as the buttons do), generous for slow PCs.
    $steps = New-Object System.Collections.Generic.List[hashtable]
    $seen = @{}
    if (-not $Plan) { throw 'The workup plan is empty.' }
    foreach ($token in $Plan.Split(',')) {
        $step = $null
        if ($token -ceq 'check') {
            $step = @{ id = 'check'; kind = 'check'; script = 'Collect-PCDoctor.ps1'; arguments = '-Mode Quick -NonInteractive'
                label = 'Check this PC'; minutes = 2; limit = 15 }
        } elseif ($token -cmatch '^disk:([A-Z]):(1024|4096)\z') {
            $size = [int]$Matches[2]
            $step = @{ id = 'disk'; kind = 'disk'; script = 'Test-PCDoctorDisk.ps1'; arguments = "-Drive $($Matches[1]) -SizeMB $size -NonInteractive"
                label = "Disk test ($($Matches[1]):, $($size / 1024) GB)"; minutes = $(if ($size -gt 1024) { 5 } else { 2 }); limit = $(if ($size -gt 1024) { 90 } else { 45 }) }
        } elseif ($token -cmatch '^network:(120|600|1800)\z') {
            $seconds = [int]$Matches[1]
            $step = @{ id = 'network'; kind = 'network'; script = 'Test-PCDoctorNetwork.ps1'; arguments = "-Seconds $seconds -NonInteractive"
                label = "Network test ($($seconds / 60) minutes)"; minutes = [int]($seconds / 60) + 1; limit = [int]($seconds / 60) + 15 }
        } elseif ($token -cmatch '^cpu:(60|120|300|600)(:temps)?\z') {
            # The monitor without a live page: it starts the test after 5
            # seconds, saves it as a run and quits (-ExitAfterTest).
            # -MaxSeconds ends it even if the test never starts.
            $seconds = [int]$Matches[1]
            $driver = $(if ($Matches[2]) { '-InstallTemperatureDriver' } else { '-NoTemperatureDriver' })
            $step = @{ id = 'cpu'; kind = 'stress'; script = 'Watch-PCDoctor.ps1'
                arguments = "-LoadTest Cpu -LoadSeconds $seconds -ExitAfterTest -MaxSeconds $($seconds + 900) $driver -NonInteractive"
                label = "CPU load test ($($seconds / 60) minutes)"; minutes = [int]($seconds / 60) + 1; limit = [int]($seconds / 60) + 15 }
        } elseif ($token -cmatch '^memory:(Quick|Standard)\z') {
            $quick = $Matches[1] -ceq 'Quick'
            $step = @{ id = 'memory'; kind = 'memory'; script = 'Test-PCDoctorMemory.ps1'; arguments = "-Duration $($Matches[1]) -NonInteractive"
                label = $(if ($quick) { 'Memory test (quick, 3 minutes)' } else { 'Memory test (standard, 15 minutes)' }); minutes = $(if ($quick) { 4 } else { 16 }); limit = $(if ($quick) { 180 } else { 600 }) }
        } else {
            throw "Not a workup step: '$token'"
        }
        if ($seen.ContainsKey($step.id)) { throw "The workup plan has $($step.id) twice." }
        $seen[$step.id] = $true
        $steps.Add($step)
    }
    return , $steps.ToArray()
}

function Write-WorkupState([string]$Text) {
    try { Add-Content -LiteralPath $workupStateFile -Encoding ASCII -Value $Text -ErrorAction Stop } catch { Write-Host "  (could not note '$Text' for the PC Doctor window: $($_.Exception.Message))" }
}

function Invoke-WorkupRunner([string]$Plan, [string]$Job = '') {
    # The administrator side of a workup: each step's script in turn, in
    # this process's console (-NoNewWindow). Started hidden by the launcher
    # with -BenchJob ($Job): each step gets its own progress file there and
    # the job's stop file, which stops the running step early (its result
    # so far is kept) and runs no further step. Returns the exit code.
    try { $Host.UI.RawUI.WindowTitle = 'PC Doctor full bench workup' } catch { }
    # Hidden, nobody reads the console: no pauses to read it.
    $pause = -not $Job
    try {
        $steps = ConvertFrom-WorkupPlan -Plan $Plan
        if ($Job -and -not (Test-BenchJobFolder -Path $Job)) { throw 'the job folder is not one PC Doctor made.' }
    } catch {
        Write-Host "PC Doctor did not start the workup: $($_.Exception.Message)" -ForegroundColor Red
        if ($pause) { Start-Sleep -Seconds 15 }
        return 2
    }
    $jobStop = ''
    if ($Job) { $jobStop = Join-Path $Job 'stop' }
    $collector = Join-Path $bundle 'app\collector'
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    New-Item -ItemType Directory -Path $workupRuns -Force | Out-Null
    # Held until the last step has ended. Two workup windows would share the
    # stop and state files (each would read the other's words as its own)
    # and run their tests side by side.
    try {
        $lock = [System.IO.File]::Open($workupLockFile, 'OpenOrCreate', 'ReadWrite', 'None')
    } catch {
        Write-Host 'PC Doctor did not start the workup: the window of an earlier workup is still running. Let it finish or close it, then start the workup again.' -ForegroundColor Red
        if ($pause) { Start-Sleep -Seconds 15 }
        return 3
    }
    Write-Host 'PC Doctor full bench workup' -ForegroundColor Cyan
    Write-Host 'Each result is sent to PC Doctor by the PC Doctor window as soon as it is saved.'
    Write-Host 'Stop the workup in the PC Doctor window to run no further steps.'
    $number = 0
    foreach ($step in $steps) {
        $number++
        if ((Test-Path -LiteralPath $workupStopFile) -or ($jobStop -and (Test-Path -LiteralPath $jobStop))) {
            Write-Host "Skipped (the workup was stopped): $($step.label)" -ForegroundColor Yellow
            Write-WorkupState "skipped $($step.id)"
            continue
        }
        Write-Host ''
        Write-Host "==== Step $number of $($steps.Count): $($step.label) ====" -ForegroundColor Cyan
        Write-WorkupState "started $($step.id)"
        # All steps share this console. A key pressed during an earlier step
        # and not read by it (Q in the CPU load test, which reads no keys,
        # or a second Q) would wait here and stop the next disk, network or
        # memory test the moment it starts.
        try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
        $code = -1
        try {
            $stepScript = Join-Path $collector $step.script
            $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $stepScript + '" ' + $step.arguments
            if ($Job -and (Test-ScriptTakesProgress -Path $stepScript)) {
                $arguments += ' -ProgressJson "' + (Join-Path $Job "progress-$($step.id).json") + '" -StopFile "' + $jobStop + '"'
            }
            $process = Start-Process -FilePath $powershell -ArgumentList $arguments -WorkingDirectory $collector -NoNewWindow -PassThru -ErrorAction Stop
            # Read now, or the exit code is lost once it has ended.
            $null = $process.Handle
            # A step that hangs is ended at twice its limit, so the rest
            # still run (the window has given up on its result by then).
            if ($process.WaitForExit([int](2 * $step.limit * 60000))) {
                $code = $process.ExitCode
            } else {
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                Write-Host "  Ended: it ran for more than $(2 * $step.limit) minutes." -ForegroundColor Red
            }
        } catch {
            Write-Host "  It did not start: $($_.Exception.Message)" -ForegroundColor Red
        }
        Write-WorkupState "ended $($step.id) $code"
    }
    Write-WorkupState 'done'
    $lock.Dispose()
    Write-Host ''
    Write-Host 'The workup is done. The PC Doctor window lists each step''s result. This window closes in 30 seconds.' -ForegroundColor Green
    if ($pause) { Start-Sleep -Seconds 30 }
    return 0
}

if ($Workup) { exit (Invoke-WorkupRunner -Plan $Workup -Job $BenchJob) }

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
    $defaults = [ordered]@{ lan = $false; port = 8080; shortcutsMade = $false; checkUpdates = $true }
    if (Test-Path -LiteralPath $settingsFile) {
        try {
            $saved = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
            # Only a real true lets other PCs in: a hand-edited "false" (a
            # string) would otherwise count as true and open the server to
            # the network.
            foreach ($name in @('lan', 'shortcutsMade', 'checkUpdates')) {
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
    # The Test center: where the server reads status.json and writes the
    # requests (only when this window made and checked that folder).
    if ($script:benchReady) { $info.EnvironmentVariables['PCDOCTOR_BENCH_DIR'] = $benchDir }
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

function Test-FolderOpenToOthers([string]$Folder) {
    # Whether an account other than this user, SYSTEM, the administrators
    # or TrustedInstaller owns the folder or may change what is in it. A
    # folder whose permissions cannot be read counts as open.
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # SYSTEM, Administrators, TrustedInstaller, CREATOR OWNER (applies to
    # whoever made the file, so only to files someone could already create)
    # and this user.
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464', 'S-1-3-0', $me)
    $write = [System.Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    try {
        $acl = Get-Acl -LiteralPath $Folder
        if ($trusted -notcontains $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value) { return $true }
        foreach ($rule in @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))) {
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
            if (($rule.FileSystemRights -band $write) -eq 0) { continue }
            if ($trusted -notcontains $rule.IdentityReference.Value) { return $true }
        }
    } catch {
        return $true
    }
    return $false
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
    foreach ($folder in @($bundle, (Join-Path $bundle 'python'), (Join-Path $bundle 'app\collector'), $PSScriptRoot)) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        if (Test-FolderOpenToOthers -Folder $folder) { return $folder }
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

function Test-InstalledShortcut([string]$Path) {
    # Whether a shortcut starts another, installed copy of PC Doctor (its
    # folder has Setup's INSTALLED.txt). A copy unzipped by hand leaves
    # those alone: they belong to Setup and its uninstaller.
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($Path).TargetPath
    if (-not $target -or $target -eq $pythonw) { return $false }
    $other = Split-Path -Parent (Split-Path -Parent $target)
    if (-not $other) { return $false }
    return (Test-Path -LiteralPath (Join-Path $other 'INSTALLED.txt'))
}

function Update-Shortcuts([string]$Root) {
    # First start: a desktop and a Start menu shortcut. Later starts: point
    # any that exist at this copy (a new version unzipped somewhere else).
    # An installed copy leaves those two to Setup, which made them as the
    # technician chose and whose uninstaller removes them: no second pair,
    # and no desktop shortcut the technician said no to.
    $paths = Get-ShortcutPaths $Root
    if (-not $script:installed) {
        $first = -not $script:settings.shortcutsMade
        foreach ($kind in @('desktop', 'menu')) {
            $exists = Test-Path -LiteralPath $paths[$kind]
            if ($exists -and (Test-InstalledShortcut $paths[$kind])) { continue }
            if ($first -or $exists) { Set-Shortcut $paths[$kind] "`"$startPyw`"" }
        }
        if ($first -and -not $Root) { $script:settings.shortcutsMade = $true; Save-Settings }
    }
    if (Test-Path -LiteralPath $paths.startup) { Set-Shortcut $paths.startup "`"$startPyw`" --background" }
}

# ---------------------------------------------------------------- updates

# At start and then once a day the window asks GitHub for this project's
# releases and, if a newer dashboard release is out, says so with a button
# that opens its page in the browser. Nothing is downloaded or installed by
# itself. The request is an ordinary HTTPS GET to api.github.com with a plain
# User-Agent and no token or cookie: nothing about this PC or its user. It
# runs in the background, so the window never waits for the network, and a
# failure goes to launcher.log only and is tried again an hour later (a PC
# started with Windows is often not online yet 15 seconds after sign-in).
# "Check for updates" in the window turns it off (launcher.json, checkUpdates).
# 100 releases a page, GitHub's most: the collector's releases are in the
# same list, newest first, and must not push the dashboard's off the page.
$updateApi = 'https://api.github.com/repos/HU3YN/PC-Doctor/releases?per_page=100'
$script:installed = Test-Path -LiteralPath $installedMarker
$script:update = $null           # @{ version; url } once a newer release is found
$script:updateJob = $null
$script:updateNextAt = (Get-Date).AddSeconds(15)

function Get-BundleVersion {
    # The version of this copy, from the VERSION.txt Build-Portable.ps1
    # writes ("PC Doctor dashboard 1.0.0 <commit>"). $null in a git copy,
    # which then never checks.
    if (-not (Test-Path -LiteralPath $versionFile)) { return $null }
    $first = [string](Get-Content -LiteralPath $versionFile -TotalCount 1)
    if ($first -cmatch '^PC Doctor dashboard (\d{1,9}(?:\.\d{1,9}){0,3})(?:\s|\z)') { return $Matches[1] }
    return $null
}

function Compare-Version([string]$A, [string]$B) {
    # -1, 0 or 1, part by part as numbers: 1.10.0 is newer than 1.9.0, and
    # 1.0 is the same as 1.0.0. Only versions matched as \d{1,9}(\.\d{1,9})*.
    $left = $A.Split('.')
    $right = $B.Split('.')
    $count = [Math]::Max($left.Count, $right.Count)
    for ($i = 0; $i -lt $count; $i++) {
        $x = [int64]0
        $y = [int64]0
        if ($i -lt $left.Count) { $x = [int64]$left[$i] }
        if ($i -lt $right.Count) { $y = [int64]$right[$i] }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}

function Select-NewerRelease($Releases, [string]$Current) {
    # From GitHub's list of releases: the newest published dashboard release
    # (tag dashboard-v<version>; drafts, pre-releases and the collector's
    # releases do not count), as @{ version; url }, if it is newer than
    # $Current; otherwise $null. Only a release page of this repository is
    # ever opened, whatever the answer holds.
    $best = $null
    foreach ($release in $Releases) {
        if (-not $release -or $release.draft -ne $false -or $release.prerelease -ne $false) { continue }
        if ([string]$release.tag_name -cnotmatch '^dashboard-v(\d{1,9}(?:\.\d{1,9}){0,3})\z') { continue }
        $version = $Matches[1]
        $url = [string]$release.html_url
        if ($url -cnotmatch '^https://github\.com/HU3YN/PC-Doctor/releases/tag/dashboard-v[0-9.]+\z') { continue }
        # The page of this very release, so the button opens what the line says.
        if ($url -cne "https://github.com/HU3YN/PC-Doctor/releases/tag/dashboard-v$version") { continue }
        if (-not $best -or (Compare-Version $version $best.version) -gt 0) { $best = @{ version = $version; url = $url } }
    }
    if ($best -and $Current -and (Compare-Version $best.version $Current) -gt 0) { return $best }
    return $null
}

function Start-UpdateCheck {
    # The request, in a runspace of its own; Watch-Updates collects the
    # answer. It returns "ok" and the answer, or "failed" and why, on the
    # lines after.
    # Windows PowerShell 5.1 may offer only TLS 1.0 by default; GitHub needs 1.2.
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    $shell = [PowerShell]::Create()
    [void]$shell.AddScript({
            param([string]$Url)
            try {
                $request = [System.Net.HttpWebRequest]::Create($Url)
                $request.Method = 'GET'
                $request.UserAgent = 'PC-Doctor-update-check'
                $request.Accept = 'application/vnd.github+json'
                $request.Timeout = 15000
                $request.ReadWriteTimeout = 15000
                # The PC's own proxy setting, if it has one (no sign-in sent).
                $request.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
                $response = $request.GetResponse()
                try {
                    $reader = New-Object System.IO.StreamReader($response.GetResponseStream(), [System.Text.Encoding]::UTF8)
                    $text = New-Object System.Text.StringBuilder
                    $chunk = New-Object char[] 65536
                    $count = $reader.Read($chunk, 0, $chunk.Length)
                    while ($count -gt 0) {
                        [void]$text.Append($chunk, 0, $count)
                        if ($text.Length -gt 4MB) { return "failed`nthe answer was over 4 MB" }
                        $count = $reader.Read($chunk, 0, $chunk.Length)
                    }
                    return "ok`n$($text.ToString())"
                } finally { $response.Close() }
            } catch {
                # Only the kind of failure (HTTP 403, a time-out, no
                # network), never a message that might hold more.
                $problem = $_.Exception
                while ($problem -and $problem -isnot [System.Net.WebException]) { $problem = $problem.InnerException }
                if (-not $problem) { return "failed`n$($_.Exception.GetType().Name)" }
                if ($problem.Response) { return "failed`nHTTP $([int]$problem.Response.StatusCode)" }
                return "failed`n$($problem.Status)"
            }
        }).AddArgument($updateApi)
    $script:updateJob = @{ shell = $shell; handle = $shell.BeginInvoke(); started = Get-Date }
}

function Watch-Updates {
    # Once a second (Watch-Server): start the daily check when it is due,
    # and read its answer when it is in.
    $job = $script:updateJob
    if ($job) {
        if ($job.handle.IsCompleted) {
            $script:updateJob = $null
            try {
                $answer = [string]($job.shell.EndInvoke($job.handle) | Select-Object -First 1)
                $status, $body = $answer -split "`n", 2
                if ($status -cne 'ok') {
                    Write-LauncherLog "update check: GitHub did not answer ($body); trying again in an hour"
                    $script:updateNextAt = (Get-Date).AddHours(1)
                    return
                }
                $releases = ConvertFrom-Json -InputObject $body
                $found = Select-NewerRelease -Releases $releases -Current $script:version
                if ($found -and (-not $script:update -or $script:update.version -ne $found.version)) {
                    Write-LauncherLog "update check: PC Doctor $($found.version) is out ($($found.url))"
                    Show-Balloon "PC Doctor $($found.version) is out. The PC Doctor window has the download."
                } elseif (-not $found) {
                    Write-LauncherLog "update check: $script:version is the newest"
                }
                $script:update = $found
            } catch {
                Write-LauncherLog "update check: could not read the answer ($($_.Exception.GetType().Name))"
            } finally {
                $job.shell.Dispose()
                Update-Menu
            }
        } elseif (((Get-Date) - $job.started).TotalSeconds -gt 60) {
            $script:updateJob = $null
            Write-LauncherLog 'update check: no answer from GitHub in 60 seconds; trying again in an hour'
            $script:updateNextAt = (Get-Date).AddHours(1)
            try { [void]$job.shell.BeginStop($null, $null) } catch { }
        }
        return
    }
    if ($script:settings.checkUpdates -and $script:version -and (Get-Date) -ge $script:updateNextAt) {
        $script:updateNextAt = (Get-Date).AddDays(1)
        try { Start-UpdateCheck } catch { Write-LauncherLog "update check: did not start ($($_.Exception.GetType().Name))" }
    }
}

function Switch-UpdateCheck {
    $script:settings.checkUpdates = -not $script:settings.checkUpdates
    Save-Settings
    if ($script:settings.checkUpdates) { $script:updateNextAt = Get-Date }
    Update-Menu
}

$script:version = Get-BundleVersion

# ---------------------------------------------------------------- window and icon

$script:quitting = $false

function Invoke-Safely([scriptblock]$Action) {
    # Every click and tick goes through here: an error is written to
    # launcher.log instead of vanishing (or stopping the launcher).
    try { & $Action } catch { Write-LauncherLog "error: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage)" }
}

function Open-Dashboard { Start-Process $script:url }

function Open-Page([string]$Path) {
    # A page of PC Doctor in the browser ($Path starts with /). The CI check
    # notes it instead (nothing may open there).
    if ($Check.IsPresent) { $script:checkOpened.Add($Path); return }
    Start-Process "$script:url$Path"
}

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
    if ($script:monitorRun -and -not $script:monitorRun.orphaned) { $what += 'The monitor keeps running, but its live page ends: stop it and start it again afterwards. A load test it runs is still sent.' }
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
    # The CI check builds the window but never shows it.
    if (-not $script:window -or $Check) { return }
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
    if (-not $script:checkRun -and -not $script:monitorRun -and -not $script:runningBenchJob) { return $true }
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "A check, test or the monitor is still running.`n`nQuit anyway? It is stopped, and its result is not sent to PC Doctor (what it saved stays in app\collector\runs, to drop on the Runs page later).",
        'Quit PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
    return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Exit-Tray {
    $script:quitting = $true
    # A running workup's administrator window starts no further step: no
    # one would send its result.
    if ($script:workupRun) { try { Set-Content -LiteralPath $workupStopFile -Value 'stop' -Encoding ASCII } catch { } }
    # A test runs hidden: nobody could stop it after this.
    if ($script:runningBenchJob) { Stop-BenchJob }
    $script:timer.Stop()
    # The Test center says at once that PC Doctor is not running here.
    if ($script:benchReady) { Remove-Item -LiteralPath $benchStatusFile -Force -ErrorAction SilentlyContinue }
    Stop-Server
    $script:icon.Visible = $false
    $script:icon.Dispose()
    if ($script:window) { $script:window.Close(); $script:window.Dispose() }
    [System.Windows.Forms.Application]::Exit()
}

# ---- "Check this PC" and the tests: each runs the collector script that
# ships in this bundle, hidden, through Start-BenchJob (Test center section
# below), as administrator where it needs it (Windows asks; the process
# itself has no window). As administrator a script never opens a browser;
# this launcher is not an administrator, so it uploads the zip the script
# writes to its own "runs" folder, watched here, and opens the result.
$collectorDir = Join-Path $bundle 'app\collector'
$collectorRuns = Join-Path $collectorDir 'runs'
$script:checkRun = $null

function Test-CheckBusy {
    # One check, test, upload, workup or monitor at a time (Get-BusyReason).
    # Asked again after every question: the timer keeps ticking while a
    # question is open, and a request from the Test center can start a
    # test meanwhile.
    $reason = Get-BusyReason
    if (-not $reason) { return $false }
    [System.Windows.Forms.MessageBox]::Show("$reason The PC Doctor window and the Test center show how far it is.", 'PC Doctor') | Out-Null
    return $true
}

function Show-BenchRefusal([string]$Kind) {
    # The window's buttons: say why this test may not run here, before its
    # questions. $true when it may not.
    $refusal = Get-BenchRefusal -Kind $Kind
    if (-not $refusal) { return $false }
    [System.Windows.Forms.MessageBox]::Show($refusal, 'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    return $true
}

function Start-WindowJob([string]$Mode, [hashtable]$Options) {
    # A button's test, the same way as the Test center's.
    $problem = Start-BenchJob -Mode $Mode -Options $Options -Origin 'window'
    if ($problem) { [System.Windows.Forms.MessageBox]::Show($problem, 'PC Doctor') | Out-Null }
}

function Start-Check([string]$Mode) {
    if (Test-CheckBusy) { return }
    # It runs as administrator: never from files another account could
    # have changed.
    if (Show-BenchRefusal -Kind 'check') { return }
    $options = @{}
    if ($Mode -eq 'Capture') {
        $go = [System.Windows.Forms.MessageBox]::Show(
            "Start your game first, then click OK.`n`nThe capture starts 15 seconds later and runs for 5 minutes while you play. Keep the game on screen.",
            'Game capture', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Information)
        if ($go -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $temps = [System.Windows.Forms.MessageBox]::Show(
            "Also read the CPU temperature?`n`nThat needs a small driver (PawnIO). It is installed for the capture and removed again afterwards.",
            'Game capture', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        $options.temps = ($temps -eq [System.Windows.Forms.DialogResult]::Yes)
    }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode $(if ($Mode -eq 'Capture') { 'capture' } else { 'check' }) -Options $options
}

function Get-UploadSession([string]$Id) {
    # The upload's session field: a workup's job id (a GUID), or '' when it
    # is not one. The server refuses anything else, which would fail the upload.
    if ($Id -cmatch '^[0-9a-f-]{36}\z') { return $Id }
    return ''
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
    if ($job.upload) {
        if (-not $job.upload.task.IsCompleted) { return }
        $task = $job.upload.task
        $job.upload.stream.Dispose()
        $job.upload.client.Dispose()
        $script:checkRun = $null
        # A step of a full workup is listed at its end (Watch-Workup reads
        # outcome); nothing opens for each step while nobody is there.
        if (-not $job.workup) { $script:workupSummary = $null }
        $job.outcome = 'unsent'
        $answer = $null
        if ($task.Status -eq 'RanToCompletion' -and $task.Result.IsSuccessStatusCode) {
            try { $answer = $task.Result.Content.ReadAsStringAsync().Result | ConvertFrom-Json } catch { }
        }
        # The Test center's runs open there; the window's open here.
        $quiet = $job.workup -or ($job.bench -and $job.bench.origin -eq 'app')
        if ($answer -and (Test-RunId $answer.run.id)) {
            $script:lastCheck = "$(([string]$answer.run.verdict).ToUpperInvariant()): $($answer.run.headline)"
            Write-LauncherLog "check uploaded: $($answer.run.id)"
            $job.outcome = [string]$answer.run.verdict
            $job.headline = [string]$answer.run.headline
            $job.runId = [string]$answer.run.id
            # The window uploads without a sign-in, so the run comes back
            # with its customer link: a workup's end opens that (Get-HealthPath).
            $job.shareKey = [string]$answer.share_key
            if ($job.bench) { $job.bench.runId = $job.runId }
            if (-not $quiet) {
                # Check this PC opens the health summary; the tests and the
                # game capture open their run, which shows their charts.
                if ($job.bench -and $job.bench.mode -eq 'check') { Open-Page (Get-HealthPath -RunId $job.runId -ShareKey $job.shareKey) }
                elseif ($answer.share_key) { Start-Process "$script:url/r/$($answer.share_key)?sent=1" } else { Start-Process "$script:url/runs/$($answer.run.id)" }
            }
        } else {
            $why = if ($task.Status -eq 'RanToCompletion') { "the server answered $([int]$task.Result.StatusCode)" } else { "$($task.Exception.InnerException.Message)" }
            Write-LauncherLog "check upload failed: $why"
            $script:lastCheck = "$what ran, but sending it to PC Doctor failed. Drop its zip on the Runs page instead."
            if (-not $job.workup) { Start-Process explorer.exe -ArgumentList "/select,`"$($job.zip)`"" }
        }
        if ($job.bench) { $job.bench.result = $job.outcome }
        Update-Menu
        return
    }
    $minutes = ((Get-Date) - $job.started).TotalMinutes
    $gaveUp = $minutes -gt $job.limit
    if ($job.progress -and -not $job.zip) {
        # The tests rewrite their progress file (the Test center's
        # progress.json) while they run, and Watch-BenchJob counts a test
        # whose process still runs as a sign of life too. A test that
        # ended (or never got past the start) leaves no zip: without this
        # the buttons stayed off for the whole limit, hours.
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
        $job.outcome = 'none'
        if ($job.bench) { $job.bench.result = 'none' }
        if (-not $job.workup) { $script:workupSummary = $null }
        $script:lastCheck = "$what did not finish (no result appeared). Open the log to see why."
        Update-Menu
        return
    }
    if (-not $job.zip) {
        if (-not (Test-Path -LiteralPath $collectorRuns)) { return }
        # Each kind takes only its own zips: a memory, disk or network test
        # that finished after it was given up must not become the next
        # check's result, nor another test's. A load test's zip is taken only
        # by a full workup's load test step (the monitor hands over its own).
        # A workup step looks for zips written since the workup started
        # ($job.since): the steps run on without waiting for an upload.
        $since = $job.started
        if ($job.since) { $since = $job.since }
        $new = Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' |
            Where-Object { $job.before -notcontains $_.FullName -and $_.LastWriteTime -ge $since.AddSeconds(-5) -and ($job.kind -eq 'stress' -or $_.Name -notlike 'PCDoctor-stress-*') } |
            Where-Object { (Get-ZipKind -Name $_.Name) -eq $job.kind } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($new) { $job.zip = $new.FullName; Write-LauncherLog "result zip found: $($new.Name)" }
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
    # A workup's steps carry its id, so the server groups exactly these runs
    # (two customers' identical laptops never merge). Left out if not set.
    $session = Get-UploadSession ([string]$job.session)
    if ($session) { $content.Add((New-Object System.Net.Http.StringContent($session)), 'session') }
    $job.upload = @{ client = $client; stream = $stream; task = $client.PostAsync("$script:direct/api/runs", $content) }
    Write-LauncherLog "sending $([System.IO.Path]::GetFileName($job.zip)) ($size bytes) to PC Doctor"
    Update-Menu
}

# ---- "Memory test": the collector's Test-PCDoctorMemory.ps1, hidden and
# as administrator, or Windows Memory Diagnostic at the next restart. The
# test writes its zip to the same "runs" folder, so Watch-Check uploads it
# and opens the result. Its progress shows in the window and the Test center.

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
    $quick = New-Button 'Quick: about 3 minutes' $true
    $quick.DialogResult = [System.Windows.Forms.DialogResult]::Yes
    $standard = New-Button 'Standard: about 15 minutes' $false
    $standard.DialogResult = [System.Windows.Forms.DialogResult]::No
    $limits = New-Text 'Each runs whole passes of every pattern until its time is up; one pass takes only seconds on a modern PC. A test inside Windows cannot reach the memory Windows itself uses, so a clean result is good evidence, not proof. Errors are strong evidence of a bad stick or slot, or of XMP/EXPO settings the PC cannot run.' 9 $true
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
    # The same guard as Check this PC: it runs as administrator.
    if (Show-BenchRefusal -Kind 'memory') { return }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode 'memory' -Options @{ duration = $choice }
}

# ---- "Disk test": the collector's Test-PCDoctorDisk.ps1 (hidden and as
# administrator, like the memory test):
# speed, latency and a read-back check on a test file on one drive, plus the
# drive's health. Its zip (PCDoctor-disktest-...) lands in the same "runs"
# folder and Watch-Check uploads it.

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
    # The same guard as Check this PC: it runs as administrator.
    if (Show-BenchRefusal -Kind 'disk') { return }
    $choice = Show-DiskTestChoice
    if (-not $choice) { return }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode 'disk' -Options @{ drive = $choice.drive; size_mb = $choice.size }
}

# ---- "Network test": the collector's Test-PCDoctorNetwork.ps1, hidden.
# It needs no administrator rights, so Windows does not
# ask. It pings the router, 1.1.1.1 and 8.8.8.8 once a second, times DNS and
# reads the Wi-Fi signal. Its zip (PCDoctor-nettest-...) lands in the same
# "runs" folder.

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
    # Not elevated, but still nothing is run from files another account
    # could have changed.
    if (Show-BenchRefusal -Kind 'network') { return }
    $seconds = Show-NetworkTestChoice
    if ($seconds -le 0) { return }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode 'network' -Options @{ seconds = $seconds }
}

# ---- "Full bench workup": the tests a technician runs on every PC on the
# bench, one after another, without anyone at the PC. A dialog picks the
# steps (Check this PC, Disk test 1 GB on the Windows drive, Network test
# 2 minutes, CPU load test 5 minutes, quick Memory test) and shows the time
# it takes. The steps run one after another in one hidden administrator
# process (this script with -Workup, Invoke-WorkupRunner above), so Windows
# asks once; the Test center starts the same with the steps it is given
# (Start-BenchJob). Here each step
# is handed to Watch-Check in turn, which uploads its zip as for the
# buttons; Watch-Workup moves on when it is sent, when the step was skipped
# (Stop) or when it ended without a result. At the end the window lists each
# step's result and the Runs page opens.
$script:workupRun = $null
$script:workupSummary = $null
$script:workupChoice = $null

function Get-WorkupPlan([bool]$QuickCheck, [string]$DiskDrive, [bool]$Network, [bool]$Cpu, [bool]$CpuTemps, [bool]$Memory) {
    # The plan for ConvertFrom-WorkupPlan, in the order the steps run: the
    # check first (the PC as it came in), the memory test last (the
    # longest), the network test before the load tests.
    $tokens = New-Object System.Collections.Generic.List[string]
    if ($QuickCheck) { $tokens.Add('check') }
    if ($DiskDrive) { $tokens.Add("disk:$($DiskDrive):1024") }
    if ($Network) { $tokens.Add('network:120') }
    if ($Cpu) { $tokens.Add($(if ($CpuTemps) { 'cpu:300:temps' } else { 'cpu:300' })) }
    if ($Memory) { $tokens.Add('memory:Quick') }
    return ($tokens.ToArray() -join ',')
}

function Get-WorkupMinutes([string]$Plan) {
    # About how long a plan takes, in minutes; 0 for an empty one.
    if (-not $Plan) { return 0 }
    $steps = ConvertFrom-WorkupPlan -Plan $Plan
    $minutes = 0
    foreach ($step in $steps) { $minutes += $step.minutes }
    return $minutes
}

function Get-WorkupChoicePlan {
    $parts = $script:workupChoice
    if (-not $parts) { return '' }
    $drive = ''
    if ($parts.disk.Checked) { $drive = $parts.system }
    return Get-WorkupPlan -QuickCheck $parts.check.Checked -DiskDrive $drive -Network $parts.network.Checked `
        -Cpu $parts.cpu.Checked -CpuTemps $parts.temps.Checked -Memory $parts.memory.Checked
}

function Update-WorkupChoice {
    # The estimate and the Start button, after every tick in the dialog.
    $parts = $script:workupChoice
    if (-not $parts) { return }
    $parts.temps.Enabled = $parts.cpu.Checked
    $plan = Get-WorkupChoicePlan
    $parts.total.Text = if ($plan) { "About $(Get-WorkupMinutes -Plan $plan) minutes in all (a slow PC takes a little longer)." } else { 'Tick at least one step.' }
    $parts.start.Enabled = [bool]$plan
}

function New-WorkupBox([string]$Text) {
    $box = New-Check $Text
    # New-Check leaves the tick to the launcher; here a click ticks it.
    $box.AutoCheck = $true
    $box.Checked = $true
    $box.add_CheckedChanged({ Invoke-Safely { Update-WorkupChoice } })
    return $box
}

function Show-WorkupChoice {
    # The plan to run, or $null for Cancel.
    $drives = Get-FixedDrives
    $system = 'C'
    if ($env:SystemDrive) { $system = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Full bench workup'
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
    $intro = New-Text 'Runs the steps you tick one after another, by themselves, in one window. Windows asks to allow it once, when it starts; after that you can walk away. Each result is sent to PC Doctor when it is ready. At the end this window lists every step''s result and the Runs page opens.' 0 $false
    $parts = @{ system = '' }
    $parts.check = New-WorkupBox 'Check this PC (about 2 minutes)'
    $parts.disk = New-WorkupBox "Disk test, 1 GB on the Windows drive $($system): (about 2 minutes, needs 8 GB free)"
    if ($drives -contains $system) { $parts.system = $system }
    else {
        $parts.disk.Text = 'Disk test: the Windows drive is not ready to test'
        $parts.disk.Checked = $false
        $parts.disk.Enabled = $false
    }
    $parts.network = New-WorkupBox 'Network test, 2 minutes'
    $parts.cpu = New-WorkupBox 'CPU load test, 5 minutes'
    $parts.temps = New-WorkupBox 'Read the CPU temperature during it: installs a small driver (PawnIO) for the test and removes it again'
    $parts.temps.Margin = (New-Pad 22 0 0 6)
    $parts.temps.MaximumSize = New-Object System.Drawing.Size((Px 358), 0)
    $parts.memory = New-WorkupBox 'Memory test, quick: whole passes for 3 minutes (about 4 minutes)'
    $parts.total = New-Text '' 0 $false
    $parts.total.Margin = (New-Pad 0 10 0 10)
    $note = New-Text 'Close other programs first: the disk, CPU and memory tests load the PC, and the PC is slow while they run. Stop the workup in the PC Doctor window to run no further steps.' 9 $true
    $parts.start = New-Button 'Start the workup' $true
    $parts.start.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cancel = New-Button 'Cancel' $false
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    foreach ($control in @($intro, $parts.check, $parts.disk, $parts.network, $parts.cpu, $parts.temps, $parts.memory, $parts.total, $note, $parts.start, $cancel)) { $panel.Controls.Add($control) }
    $dialog.Controls.Add($panel)
    $dialog.AcceptButton = $parts.start
    $dialog.CancelButton = $cancel
    $script:workupChoice = $parts
    $plan = ''
    try {
        Update-WorkupChoice
        $answer = $dialog.ShowDialog($script:window)
        $plan = Get-WorkupChoicePlan
    } finally {
        $script:workupChoice = $null
        $dialog.Dispose()
    }
    if ($answer -ne [System.Windows.Forms.DialogResult]::OK -or -not $plan) { return $null }
    return $plan
}

function Test-WorkupWindowOpen {
    # Whether the administrator window of an earlier workup still runs: it
    # holds the lock file open (Invoke-WorkupRunner), for example after PC
    # Doctor quit in the middle of a workup and was started again.
    if (-not (Test-Path -LiteralPath $workupLockFile -PathType Leaf)) { return $false }
    try {
        $file = [System.IO.File]::Open($workupLockFile, 'Open', 'Read', 'None')
        $file.Dispose()
        return $false
    } catch [System.IO.FileNotFoundException] {
        return $false
    } catch [System.IO.IOException] {
        return $true
    } catch {
        return $false
    }
}

function Start-Workup {
    # The button starts a workup, or stops the running one.
    if ($script:workupRun) { Stop-Workup; return }
    if (Test-CheckBusy) { return }
    # The same guard as Check this PC (the steps run as administrator), and
    # no second workup beside one still running from before.
    if (Show-BenchRefusal -Kind 'workup') { return }
    $plan = Show-WorkupChoice
    if (-not $plan) { return }
    if (Test-CheckBusy) { return }
    $steps = ConvertFrom-WorkupPlan -Plan $plan
    $ids = [string[]]@($steps | ForEach-Object { $_.id })
    Start-WindowJob -Mode 'workup' -Options @{ steps = $ids; temps = $plan.Contains(':temps') }
}

function Start-WorkupStep {
    # Hands the next step to Watch-Check (its zip is uploaded as for the
    # buttons), or ends the workup after the last one.
    $w = $script:workupRun
    $w.index = $w.index + 1
    if ($w.index -ge $w.steps.Count) { Complete-Workup; return }
    $step = $w.steps[$w.index]
    $job = @{ before = $w.before; started = Get-Date; since = $w.started; limit = $step.limit; zip = $null; size = -1; upload = $null; kind = $step.kind; workup = $true }
    if ($w.bench) { $job.session = Get-UploadSession ([string]$w.bench.id) }
    if ($step.progress) { $job.progress = $step.progress; $job.lastSign = Get-Date }
    $step.status = 'running'
    $w.job = $job
    $script:checkRun = $job
}

function Read-WorkupState {
    # What the administrator window noted: step id -> started, ended or
    # skipped. Only these words are taken from the file.
    $state = @{}
    try {
        if (Test-Path -LiteralPath $workupStateFile -PathType Leaf) {
            foreach ($line in @(Get-Content -LiteralPath $workupStateFile -TotalCount 50 -ErrorAction Stop)) {
                if ([string]$line -cmatch '^(started|ended|skipped) (check|disk|network|cpu|memory)\b') { $state[$Matches[2]] = $Matches[1] }
            }
        }
    } catch { }
    return $state
}

function Watch-Workup {
    # After Watch-Check, every second while a workup runs.
    $w = $script:workupRun
    if (-not $w) { return }
    $step = $w.steps[$w.index]
    $job = $w.job
    if ([object]::ReferenceEquals($script:checkRun, $job)) {
        # Still waiting for its zip. The administrator window skipped this
        # step (Stop), or ended it without a zip, or was closed: move on
        # instead of waiting for the step's whole time limit.
        if ($job.zip -or $job.upload) { $w.quietSince = $null; return }
        $state = (Read-WorkupState)[$step.id]
        # A process that cannot be asked counts as running: the state file
        # and the time limits still end the step.
        $gone = $false
        try { $gone = [bool]$w.process.HasExited } catch { }
        if ($state -eq 'skipped' -or ($gone -and -not $state)) {
            $step.status = 'skipped'
        } elseif ($state -eq 'ended' -or $gone) {
            # A test writes its zip before it ends: a few seconds for
            # Watch-Check to find it.
            if (-not $w.quietSince) { $w.quietSince = Get-Date; return }
            if (((Get-Date) - $w.quietSince).TotalSeconds -lt 20) { return }
            $step.status = 'none'
        } else {
            # Not started there yet: the step before it can still run in
            # the administrator window (up to twice its limit) after this
            # window gave up on it. Its time limits in Watch-Check count
            # from when it starts, or it was given up before it began.
            if ($state -ne 'started') {
                $job.started = Get-Date
                if ($job.progress) { $job.lastSign = Get-Date }
            }
            return
        }
        $script:checkRun = $null
    } else {
        $step.status = switch ([string]$job.outcome) {
            'ok' { 'passed' }
            'warning' { 'warning' }
            'critical' { 'critical' }
            'unsent' { 'unsent' }
            default { 'none' }
        }
        $step.headline = [string]$job.headline
        $step.runId = [string]$job.runId
        $step.shareKey = [string]$job.shareKey
    }
    $w.quietSince = $null
    Write-LauncherLog "workup: $($step.id) $($step.status)"
    Start-WorkupStep
    Update-Menu
}

function Stop-Workup {
    # The steps after the running one do not start, and the running one
    # stops early, keeping its result so far (Stop-BenchJob).
    $w = $script:workupRun
    if (-not $w -or $w.stopping) { return }
    $what = 'the full bench workup'
    if ($w.bench -and $w.bench.options -and $w.bench.options.diagnose) { $what = 'the diagnosis' }
    $sure = [System.Windows.Forms.MessageBox]::Show(
        "Stop $($what)?`n`nThe step running now stops early and keeps what it measured so far, which is sent as usual. The steps after it do not run.",
        'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($sure -ne [System.Windows.Forms.DialogResult]::Yes -or -not $script:workupRun) { return }
    Stop-BenchJob
}

function Get-WorkupNote {
    # The line under the buttons while a workup runs.
    $w = $script:workupRun
    if (-not $w) { return $null }
    $index = [Math]::Max(0, [Math]::Min($w.index, $w.steps.Count - 1))
    $step = $w.steps[$index]
    $name = 'Full bench workup'
    if ($w.bench -and $w.bench.label) { $name = [string]$w.bench.label }
    $text = "$name, step $($index + 1) of $($w.steps.Count): $($step.label)."
    $line = $null
    if ($w.bench) { $line = Format-BenchProgressLine $w.bench.progress }
    if ($script:checkRun -and $script:checkRun.upload) { $text += ' Sending its result to PC Doctor ...' }
    elseif ($line) { $text += " $line." }
    else { $text += ' It runs in the background.' }
    if ($w.stopping) { $text += ' Stopping after this step.' }
    return $text
}

function Format-WorkupSummary($Steps, [int]$Minutes, [string]$Name = 'Full bench workup') {
    # What the window shows when a workup is over: a count, then one line a
    # step. A WARNING or CRITICAL diagnosis counts as failed.
    $passed = 0
    $failed = 0
    $skipped = 0
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($step in $Steps) {
        $headline = [string]$step.headline
        if ($headline.Length -gt 90) { $headline = $headline.Substring(0, 87) + '...' }
        switch ([string]$step.status) {
            'passed' { $passed++; $result = 'passed' }
            'warning' { $failed++; $result = 'failed (WARNING)' }
            'critical' { $failed++; $result = 'failed (CRITICAL)' }
            'unsent' { $failed++; $result = 'not sent: drop its zip (app\collector\runs) on the Runs page' }
            'skipped' { $skipped++; $result = 'skipped' }
            default { $failed++; $result = 'failed: no result appeared' }
        }
        if ($headline -and @('passed', 'warning', 'critical') -contains $step.status) { $result += ": $headline" }
        $lines.Add("- $($step.label): $result")
    }
    $head = "$Name done in $Minutes min: $passed passed, $failed failed, $skipped skipped."
    return (@($head) + $lines.ToArray()) -join "`n"
}

function Complete-Workup {
    # The last step is done: the result of each step here, the Runs page in
    # the browser, and the runs folder if a zip could not be sent.
    $w = $script:workupRun
    $script:workupRun = $null
    foreach ($file in @($workupStopFile, $workupStateFile)) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    $minutes = [int][Math]::Round(((Get-Date) - $w.started).TotalMinutes)
    $name = 'Full bench workup'
    if ($w.bench -and $w.bench.label) { $name = [string]$w.bench.label }
    $script:workupSummary = Format-WorkupSummary -Steps $w.steps -Minutes $minutes -Name $name
    Write-LauncherLog "workup done: $(($w.steps | ForEach-Object { "$($_.id) $($_.status)" }) -join ', ')"
    if (@($w.steps | Where-Object { $_.status -eq 'unsent' }).Count) { Start-Process explorer.exe -ArgumentList "`"$collectorRuns`"" }
    # Started in the Test center: it shows each step's result there.
    if ($w.bench -and $w.bench.origin -eq 'app') { return }
    # The health summary of its check (or its last result): what is wrong,
    # which parts to replace or repair, what was not tested.
    Open-Page (Get-WorkupResultPath -Steps $w.steps)
    Show-Balloon "$name is done. Your browser shows what was found; the PC Doctor window lists each step's result."
    Show-Window
}

# ---- "Diagnose this PC": the window's main button, and Setup's "Diagnose
# this PC now" (start.pyw --diagnose, -Diagnose here). It is the full bench
# workup with every step at its usual setting, chosen here so nobody has to:
# Check this PC, the disk test (1 GB on the Windows drive, when it has the
# room), the network test (2 minutes), the CPU load test (5 minutes, with
# the CPU temperature) and the quick memory test. It starts hidden through
# Start-BenchJob like the workup, so Windows asks once; the Test center
# opens to watch it, and at the end the health summary of its check opens
# (Complete-Workup, Get-WorkupResultPath).
# On a fresh install the browser first asks for the account (the Test
# center needs the sign-in), but the diagnosis does not wait for it: it
# runs in this window's hidden process, its results are sent without a
# sign-in (each comes back with its customer link) and the summary opens
# through that link. The window's line says so (Get-DiagnoseNote).
$script:diagnosePending = $false
$script:diagnoseProblem = $null
$script:accountCheck = $null

function Test-SystemDriveTestable {
    # The Windows drive is ready and has the 8 GB the disk test needs free.
    $system = 'C'
    if ($env:SystemDrive) { $system = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    if ((Get-FixedDrives) -notcontains $system) { return $false }
    try { return ((New-Object System.IO.DriveInfo $system).AvailableFreeSpace -ge [int64]8GB) } catch { return $false }
}

function Get-DiagnoseSteps([bool]$DiskReady) {
    # The diagnosis's steps, in the workup's order (Get-WorkupPlan).
    if ($DiskReady) { return , [string[]]@('check', 'disk', 'network', 'cpu', 'memory') }
    return , [string[]]@('check', 'network', 'cpu', 'memory')
}

function Get-HealthPath([string]$RunId, [string]$ShareKey) {
    # The health summary of a run (/runs/<id>/health), built from it and
    # the same PC's other recent runs. The window sends its results without
    # a sign-in, so it has the run's customer link: that opens without one
    # too, and ?sent=1 marks it as this browser's own (as on the run page).
    if ($ShareKey -cmatch '^[A-Za-z0-9_-]{16,200}\z') { return "/r/$ShareKey/health?sent=1" }
    if (Test-RunId $RunId) { return "/runs/$RunId/health" }
    return '/'
}

function Get-WorkupResultPath($Steps) {
    # Where a finished workup opens: the health summary of its check's run,
    # else of the last step that has a run, else the Runs page.
    $best = $null
    foreach ($step in $Steps) {
        if (-not (Test-RunId ([string]$step.runId))) { continue }
        $best = $step
        if ($step.id -eq 'check') { break }
    }
    if (-not $best) { return '/' }
    return Get-HealthPath -RunId ([string]$best.runId) -ShareKey ([string]$best.shareKey)
}

function Test-AccountNeeded {
    # Whether PC Doctor here has no account yet: then the browser shows the
    # account setup, and the Test center only once it is made. Asked at most
    # every 20 seconds (the window's line is redrawn every second).
    $now = Get-Date
    if ($script:accountCheck -and ($now - $script:accountCheck.at).TotalSeconds -lt 20) { return [bool]$script:accountCheck.needed }
    $needed = $false
    try { $needed = [bool](Invoke-RestMethod -Uri "$script:direct/api/auth/status" -TimeoutSec 2 -UseBasicParsing).setup_needed } catch { $needed = $false }
    $script:accountCheck = @{ at = $now; needed = $needed }
    return $needed
}

function Test-DiagnoseJob($Job) {
    # Whether this job is a diagnosis (Start-Diagnosis marks its options).
    return [bool]($Job -and $Job.options -is [hashtable] -and $Job.options.diagnose)
}

function Get-DiagnoseNote {
    # Added to the window's line while a diagnosis runs.
    if (Test-AccountNeeded) { return 'It runs without you. Your browser shows it live once you have made your account there; the summary opens by itself at the end either way.' }
    return 'It runs without you; the summary opens in your browser at the end.'
}

function Start-Diagnosis([switch]$Auto) {
    # The main button, or -Diagnose ($Auto: Setup's tick box was the yes,
    # so nothing is asked and nothing waits for a click). Returns $null, or
    # why it did not start. A diagnosis already running: show it.
    if (Test-DiagnoseJob $script:runningBenchJob) { Open-Page '/bench'; return $null }
    $problem = $null
    if ($Auto) {
        $problem = Get-BusyReason
        if (-not $problem) { $problem = Get-BenchRefusal -Kind 'workup' }
    } else {
        if (Test-CheckBusy) { return 'busy' }
        # The same guard as the workup: its steps run as administrator.
        if (Show-BenchRefusal -Kind 'workup') { return 'refused' }
        $go = [System.Windows.Forms.MessageBox]::Show(
            "Diagnose this PC?`n`nPC Doctor checks it, then tests the drive, the network, the CPU and the memory, one after another, by itself: about 15 minutes. Windows asks once to allow it; after that you can walk away. For the CPU temperature it installs a small driver (PawnIO) and removes it again.`n`nClose other programs first: the PC is slow while the tests run. When it is done, your browser shows what is wrong and which parts need replacing or repairing.",
            'Diagnose this PC', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($go -ne [System.Windows.Forms.DialogResult]::OK) { return 'cancelled' }
        if (Test-CheckBusy) { return 'busy' }
    }
    $steps = Get-DiagnoseSteps -DiskReady (Test-SystemDriveTestable)
    if (-not $problem) {
        $problem = Start-BenchJob -Mode 'workup' -Options @{ steps = $steps; temps = $true; diagnose = $true } -Origin 'window'
    }
    if ($problem) {
        Write-LauncherLog "diagnosis not started: $problem"
        if ($Auto) {
            # Nobody clicked: say it in the window, and open PC Doctor as a
            # plain start would.
            $script:diagnoseProblem = [string]$problem
            Open-Dashboard
            Update-Menu
        } else {
            [System.Windows.Forms.MessageBox]::Show([string]$problem, 'PC Doctor') | Out-Null
        }
        return [string]$problem
    }
    $script:diagnoseProblem = $null
    $script:accountCheck = $null
    Write-LauncherLog "diagnosis started: $($steps -join ', ')"
    # ?diagnosing=1: the account setup page, shown first on a fresh
    # install, says the diagnosis already runs.
    Open-Page '/bench?diagnosing=1'
    Update-Menu
    return $null
}

# ---- "Save event logs": the Windows event logs (System, Application,
# Setup) as .evtx files for Event Viewer, in a new folder in the collector's
# runs folder, which opens afterwards. They hold user names and program
# paths, so they stay on this PC: never in a run, never uploaded. The
# collector does the saving (-EventLogsOnly), as administrator like a check,
# hidden; the folder opens when it is done.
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
    if ($script:eventLogs) {
        [System.Windows.Forms.MessageBox]::Show('The event logs are being saved. Their folder opens when they are.', 'PC Doctor') | Out-Null
        return
    }
    $arguments = '-EventLogsOnly -EventDays 30'
    if ($choice -eq [System.Windows.Forms.DialogResult]::No) { $arguments = '-EventLogsOnly -WholeEventLogs' }
    # Hidden, as administrator; Watch-EventLogs opens the folder at the end.
    $command = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $collectorDir 'Collect-PCDoctor.ps1') + '" ' + $arguments + ' -NonInteractive'
    $script:eventLogs = @{ launch = (Start-HiddenProcess -Arguments $command -Elevated (Test-RunElevated)); process = $null; started = Get-Date }
    Write-LauncherLog "event logs: $arguments"
}

# ---- "Monitor this PC" and "CPU load test": the collector's monitor
# (Watch-PCDoctor.ps1) runs hidden as administrator and sends its readings
# to a live session on this server; the live page opens here, in the
# browser, from this window (never from the administrator side). A load
# test the monitor finishes is saved as a run in the collector's runs folder
# (PCDoctor-stress-*.zip), which is uploaded from here like a check. The
# window's Stop button or the Test center stops it (its stop file).
$script:monitorRun = $null
# Two lines at most, as the window must fit a 150% screen.
$script:checkIdleNote = 'Check this PC: about a minute, for crashes, shutdowns and failing drives. Every test runs in the background; the Test center shows it live.'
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
    # The window's "Monitor this PC": starts the monitor, or shows the
    # running one's live page.
    if ($script:monitorRun) {
        if ($script:monitorRun.orphaned) {
            # Its session ended with the server it was opened on.
            [System.Windows.Forms.MessageBox]::Show('PC Doctor restarted its server, so the running monitor''s live page ended. Stop it, then start it again here.', 'PC Doctor') | Out-Null
        } else {
            Start-Process "$script:url/live/$($script:monitorRun.session)"
        }
        return
    }
    if (Test-CheckBusy) { return }
    # The monitor runs as administrator: never from files another account
    # could have changed (as for Check this PC).
    if (Show-BenchRefusal -Kind 'monitor') { return }
    $temps = Read-TemperatureChoice 'Monitor this PC' 'It is installed while the monitor runs and removed again when you stop it.'
    if ($null -eq $temps) { return }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode 'monitor' -Options @{ temps = $temps }
}

function Read-TemperatureChoice([string]$Title, [string]$When) {
    # $true, $false, or $null for Cancel.
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Also read the CPU temperature?`n`nThat needs a small driver (PawnIO). $When",
        $Title, [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -eq [System.Windows.Forms.DialogResult]::Cancel) { return $null }
    return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Start-LoadTest {
    # The CPU load test or the power test, with the monitor's live page.
    if (Test-CheckBusy) { return }
    if (Show-BenchRefusal -Kind 'cpu') { return }
    $choice = Show-LoadTestDialog
    if (-not $choice) { return }
    $temps = Read-TemperatureChoice $(if ($choice.Kind -eq 'Power') { 'Power test' } else { 'CPU load test' }) 'It is installed for the test and removed again afterwards.'
    if ($null -eq $temps) { return }
    if (Test-CheckBusy) { return }
    Start-WindowJob -Mode $choice.Kind.ToLowerInvariant() -Options @{ seconds = $choice.Seconds; temps = $temps }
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
            $script:checkRun = @{ before = @(); started = Get-Date; limit = 10; zip = $new.FullName; size = -1; upload = $null; kind = 'stress'; bench = $run.bench }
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

# ---------------------------------------------------------------- Test center (bench folder)

# Every check and test runs hidden (no console window). It is started and
# followed from the dashboard's Test center (/bench) or from this window's
# buttons, both through Start-BenchJob. The window and the server meet in
# the bench folder in the PC Doctor folder:
#   requests\<id>.json  written by the server (POST /api/bench/start and
#                       /stop), read once here and deleted
#   jobs\<id>\          one folder a job: progress.json (a workup:
#                       progress-<step>.json) written by the test, the stop
#                       file written here, and "finished" once it is over
#   status.json         written here every second while busy, every 5
#                       seconds otherwise; the server reads it (GET /api/bench)
# Only this user, SYSTEM and the administrators can open the folder. The
# server never makes it: no folder, no Test center.
$benchDir = Join-Path $homeDir 'bench'
$benchRequests = Join-Path $benchDir 'requests'
$benchJobs = Join-Path $benchDir 'jobs'
$benchStatusFile = Join-Path $benchDir 'status.json'
$powershellExe = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$benchKinds = @('check', 'disk', 'network', 'cpu', 'power', 'memory', 'workup', 'monitor')
$benchSteps = @('check', 'disk', 'network', 'cpu', 'memory')
$benchIdPattern = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z'
$benchUtf8 = New-Object System.Text.UTF8Encoding($false)
$script:benchReady = $false
$script:runningBenchJob = $null        # the running job
$script:benchLast = $null       # the last one that ended, shown until the next starts
$script:benchHistory = New-Object System.Collections.Generic.List[object]
$script:benchStatusErrorAt = [datetime]::MinValue
$script:benchStatusAt = [datetime]::MinValue
$script:eventLogs = $null
$script:bundleOnNetwork = $false

function New-UserOnlyFolder([string]$Path) {
    # A new folder only this user, SYSTEM and the administrators can open,
    # made with that access from the start. An existing one is kept.
    if (Test-Path -LiteralPath $Path) { return }
    $security = New-Object System.Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $propagate = [System.Security.AccessControl.PropagationFlags]::None
    foreach ($sid in @([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544')) {
        $identity = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $security.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', $inherit, $propagate, 'Allow')))
    }
    $null = [System.IO.Directory]::CreateDirectory($Path, $security)
}

function Remove-BenchJobFolder([string]$Path) {
    # Only the files a job leaves, then the empty folder: never anything
    # behind a link.
    try {
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -File -Force -ErrorAction Stop)) {
            if ($file.Name -cmatch '^(progress(-[a-z]+)?\.json(\.tmp)?|stop|finished)\z') { Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue }
        }
        [System.IO.Directory]::Delete($Path, $false)
    } catch { }
}

function Initialize-BenchFolder {
    # Makes and checks the bench folder. A folder that is a link or that
    # other accounts can change is not used: the Test center stays off
    # (the server sees no status) and the buttons run without live progress.
    $script:benchReady = $false
    try {
        foreach ($folder in @($benchDir, $benchRequests, $benchJobs)) {
            New-UserOnlyFolder $folder
            $item = Get-Item -LiteralPath $folder -Force
            if (-not $item.PSIsContainer -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { throw "$folder is not a plain folder" }
            if (Test-FolderOpenToOthers -Folder $folder) { throw "other accounts on this PC can change $folder" }
        }
    } catch {
        Write-LauncherLog "test center: off ($($_.Exception.Message))"
        return
    }
    $script:benchReady = $true
    # A test left running by a launcher that did not quit (ended in Task
    # Manager, or Windows signed out) runs hidden and nobody sends its
    # result: it is stopped. Ended jobs beyond the newest 20 are removed.
    $folders = @(Get-ChildItem -LiteralPath $benchJobs -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -cmatch $benchIdPattern -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
            Sort-Object LastWriteTimeUtc -Descending)
    $count = 0
    foreach ($folder in $folders) {
        $count++
        if (Test-Path -LiteralPath (Join-Path $folder.FullName 'finished')) {
            if ($count -gt 20) { Remove-BenchJobFolder $folder.FullName }
            continue
        }
        try {
            [System.IO.File]::WriteAllText((Join-Path $folder.FullName 'stop'), 'stop')
            [System.IO.File]::WriteAllText((Join-Path $folder.FullName 'finished'), 'stopped')
            Write-LauncherLog "test center: stopped job $($folder.Name), left running from before"
        } catch { }
    }
    # Requests from before this start are not acted on.
    foreach ($file in @(Get-ChildItem -LiteralPath $benchRequests -File -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
    }
}

function Test-BundleOnNetwork {
    # An administrator process cannot see a mapped network drive (Windows
    # keeps those per sign-in): from one, the tests run without
    # administrator rights, as PCDoctor.cmd does.
    try {
        if ($bundle.StartsWith('\\')) { return $true }
        return ([string](New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($bundle))).DriveType -eq 'Network')
    } catch { return $false }
}

function Test-RunElevated {
    return ($env:PCDOCTOR_NO_ELEVATE -ne '1') -and -not $script:bundleOnNetwork
}

# ---- reading JSON strictly (requests and progress files come from other
# processes: only known fields, each of the right type, are used)

function Test-IsJsonObject($Value) {
    return ($null -ne $Value) -and ($Value.GetType().FullName -eq 'System.Management.Automation.PSCustomObject')
}

function Test-IsJsonInteger($Value) {
    return ($Value -is [int]) -or ($Value -is [long])
}

function Get-JsonValue($Object, [string]$Name) {
    # A field of a parsed JSON object by its exact name (PowerShell's own
    # lookup ignores case), or $null. An array comes back whole.
    if (-not (Test-IsJsonObject $Object)) { return $null }
    foreach ($property in $Object.PSObject.Properties) {
        if ($property.Name -ceq $Name) { return , $property.Value }
    }
    return $null
}

function Get-JsonExtraName($Object, [string[]]$Allowed) {
    # The first field of the object not in $Allowed (exact case), or $null.
    foreach ($property in $Object.PSObject.Properties) {
        if ($Allowed -cnotcontains $property.Name) { return $property.Name }
    }
    return $null
}

function Get-PlainText($Value, [int]$Max) {
    # Printable ASCII only, trimmed and cut to $Max; $null for anything
    # that is not a string, or nothing left.
    if ($Value -isnot [string]) { return $null }
    $text = ($Value -replace '[^\x20-\x7E]', '').Trim()
    if ($text.Length -gt $Max) { $text = $text.Substring(0, $Max).TrimEnd() }
    if (-not $text) { return $null }
    return $text
}

function Get-BenchEnum($Value, [string[]]$Choices) {
    if ($Value -is [string] -and $Choices -ccontains $Value) { return $Value }
    return $null
}

function Get-BenchNumber($Value, [double]$Min, [double]$Max) {
    # A finite JSON number within the limits, or $null.
    if (-not (($Value -is [int]) -or ($Value -is [long]) -or ($Value -is [double]) -or ($Value -is [decimal]))) { return $null }
    $number = [double]$Value
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -lt $Min -or $number -gt $Max) { return $null }
    return $number
}

function Get-BenchWhole($Value, [double]$Min, [double]$Max) {
    $number = Get-BenchNumber $Value $Min $Max
    if ($null -eq $number) { return $null }
    return [int64][Math]::Round($number)
}

function Format-BenchTime($Date) {
    # $null (a time not known yet, e.g. a job whose process has not started)
    # gives $null, which status.json allows; a [datetime] parameter threw on
    # it and stopped the window (CI, 2026-12-20).
    if ($null -eq $Date) { return $null }
    return ([datetime]$Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-NullIfEmpty($Text) {
    if ($Text) { return [string]$Text }
    return $null
}

function Test-RunId($Id) {
    # A run id as the server gives them (and the status's run_url takes).
    return ($Id -is [string]) -and ($Id -cmatch '^[A-Za-z0-9_-]{1,64}\z')
}

# ---- requests

function ConvertTo-BenchOptions([string]$Kind, $Options) {
    # The options of a start request: only those of its kind, each only
    # with the values the Test center offers; a missing one takes the
    # buttons' default. Returns @{ options; error }.
    $result = @{ options = @{}; error = '' }
    $allowed = @()
    switch ($Kind) {
        'disk' { $allowed = @('drive', 'size_mb') }
        'network' { $allowed = @('seconds') }
        'cpu' { $allowed = @('seconds', 'temps') }
        'power' { $allowed = @('seconds', 'temps') }
        'memory' { $allowed = @('duration') }
        'workup' { $allowed = @('steps', 'temps') }
        'monitor' { $allowed = @('temps') }
    }
    if ($null -ne $Options) {
        if (-not (Test-IsJsonObject $Options)) { $result.error = 'the options are not a JSON object'; return $result }
        $extra = Get-JsonExtraName $Options $allowed
        if ($null -ne $extra) { $result.error = "the $Kind test has no option '$(Get-PlainText $extra 40)'"; return $result }
    }
    $o = $result.options
    if ($allowed -ccontains 'temps') {
        $temps = Get-JsonValue $Options 'temps'
        if ($null -ne $temps -and $temps -isnot [bool]) { $result.error = 'temps must be true or false'; return $result }
        $o.temps = ($temps -eq $true)
    }
    switch ($Kind) {
        'disk' {
            $o.drive = ''
            $drive = Get-JsonValue $Options 'drive'
            if ($null -ne $drive) {
                if ($drive -isnot [string] -or $drive -cnotmatch '^[A-Za-z]\z') { $result.error = 'the drive must be one letter'; return $result }
                $o.drive = $drive.ToUpperInvariant()
            }
            $o.size_mb = 1024
            $size = Get-JsonValue $Options 'size_mb'
            if ($null -ne $size) {
                if (-not (Test-IsJsonInteger $size) -or @(1024, 4096) -notcontains $size) { $result.error = 'size_mb must be 1024 or 4096'; return $result }
                $o.size_mb = [int]$size
            }
        }
        'network' {
            $o.seconds = 120
            $seconds = Get-JsonValue $Options 'seconds'
            if ($null -ne $seconds) {
                if (-not (Test-IsJsonInteger $seconds) -or @(120, 600, 1800) -notcontains $seconds) { $result.error = 'seconds must be 120, 600 or 1800'; return $result }
                $o.seconds = [int]$seconds
            }
        }
        { $_ -eq 'cpu' -or $_ -eq 'power' } {
            $o.seconds = 300
            $seconds = Get-JsonValue $Options 'seconds'
            if ($null -ne $seconds) {
                if (-not (Test-IsJsonInteger $seconds) -or @(60, 120, 300, 600, 900, 1800) -notcontains $seconds) { $result.error = 'seconds must be 60, 120, 300, 600, 900 or 1800'; return $result }
                $o.seconds = [int]$seconds
            }
        }
        'memory' {
            $o.duration = 'Quick'
            $duration = Get-JsonValue $Options 'duration'
            if ($null -ne $duration) {
                if ($null -eq (Get-BenchEnum $duration @('Quick', 'Standard'))) { $result.error = 'duration must be Quick or Standard'; return $result }
                $o.duration = $duration
            }
        }
        'workup' {
            $o.steps = $benchSteps
            $steps = Get-JsonValue $Options 'steps'
            if ($null -ne $steps) {
                if ($steps -isnot [array] -or $steps.Count -lt 1 -or $steps.Count -gt $benchSteps.Count) { $result.error = 'steps must list one to five steps'; return $result }
                $last = -1
                foreach ($step in $steps) {
                    $index = -1
                    if ($step -is [string]) { $index = [Array]::IndexOf([string[]]$benchSteps, $step) }
                    if ($index -le $last) { $result.error = 'steps must be check, disk, network, cpu and memory, each once, in that order'; return $result }
                    $last = $index
                }
                $o.steps = [string[]]$steps
            }
        }
    }
    return $result
}

function ConvertFrom-BenchRequest([string]$Text, [datetime]$Now) {
    # A request file from the server, checked field by field. $Now is the
    # time in UTC (the file's own age is checked by Watch-Requests).
    # Returns ignore (dropped: not readable, no job id, not from the last 2
    # minutes), or ok with the kind and its options in full, or why it is
    # refused (error), which the status then shows.
    $result = @{ ignore = $true; ok = $false; id = ''; action = ''; kind = ''; options = $null; error = '' }
    if (-not $Text -or $Text.Length -gt 4096) { $result.error = 'empty or too long'; return $result }
    try { $request = ConvertFrom-Json -InputObject $Text -ErrorAction Stop } catch { $result.error = 'not JSON'; return $result }
    if (-not (Test-IsJsonObject $request)) { $result.error = 'not a JSON object'; return $result }
    $id = Get-JsonValue $request 'id'
    if ($id -isnot [string] -or $id -cnotmatch $benchIdPattern) { $result.error = 'no job id'; return $result }
    $result.id = $id
    $version = Get-JsonValue $request 'v'
    if (-not (Test-IsJsonInteger $version) -or $version -ne 1) { $result.error = 'not version 1'; return $result }
    $action = Get-BenchEnum (Get-JsonValue $request 'action') @('start', 'stop')
    if (-not $action) { $result.error = 'no action'; return $result }
    $result.action = $action
    $at = Get-JsonValue $request 'requested_at'
    if ($null -ne $at) {
        $when = [datetime]::MinValue
        $styles = [System.Globalization.DateTimeStyles]'AdjustToUniversal, AssumeUniversal'
        if ($at -isnot [string] -or $at.Length -gt 40 -or -not [datetime]::TryParse($at, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$when)) {
            $result.error = 'requested_at is not a time'
            return $result
        }
        if ([Math]::Abs(($Now - $when).TotalMinutes) -gt 2) { $result.error = 'not asked in the last 2 minutes'; return $result }
    }
    $result.ignore = $false
    $allowed = @('v', 'id', 'action', 'requested_at')
    if ($action -ceq 'start') { $allowed += @('kind', 'options') }
    $extra = Get-JsonExtraName $request $allowed
    if ($null -ne $extra) { $result.error = "the request has an unknown field '$(Get-PlainText $extra 40)'"; return $result }
    if ($action -ceq 'stop') { $result.ok = $true; return $result }
    $kind = Get-BenchEnum (Get-JsonValue $request 'kind') $benchKinds
    if (-not $kind) { $result.error = 'not a kind of test PC Doctor runs'; return $result }
    $result.kind = $kind
    $checked = ConvertTo-BenchOptions -Kind $kind -Options (Get-JsonValue $request 'options')
    if ($checked.error) { $result.error = $checked.error; return $result }
    $result.options = $checked.options
    $result.ok = $true
    return $result
}

# ---- progress files

function ConvertTo-BenchLive([string]$Kind, $Live) {
    # The live numbers of a progress file: only those its kind has, numbers
    # or one of the known words (never names, paths or addresses).
    $big = 1e12
    $out = [ordered]@{}
    switch ($Kind) {
        'check' {
            $out.step = Get-BenchEnum (Get-JsonValue $Live 'step') @('specs', 'safety', 'startup', 'events', 'disks', 'upload')
        }
        'disk' {
            $out.test = Get-BenchEnum (Get-JsonValue $Live 'test') @('seq_read', 'seq_write', 'rand_read_qd1', 'rand_write_qd1', 'rand_read_qd32', 'rand_write_qd32', 'prepare')
            foreach ($name in @('mb_s', 'iops', 'errors')) { $out[$name] = Get-BenchNumber (Get-JsonValue $Live $name) 0 $big }
        }
        'network' {
            $targets = New-Object System.Collections.Generic.List[object]
            $given = Get-JsonValue $Live 'targets'
            if ($given -is [array]) {
                foreach ($target in $given) {
                    if ($targets.Count -ge 5) { break }
                    $name = Get-BenchEnum (Get-JsonValue $target 'name') @('router', '1.1.1.1', '8.8.8.8')
                    if (-not $name) { continue }
                    $entry = [ordered]@{ name = $name }
                    $entry.last_ms = Get-BenchNumber (Get-JsonValue $target 'last_ms') 0 $big
                    $entry.loss_pct = Get-BenchNumber (Get-JsonValue $target 'loss_pct') 0 100
                    $entry.median_ms = Get-BenchNumber (Get-JsonValue $target 'median_ms') 0 $big
                    $targets.Add($entry)
                }
            }
            $out.targets = $targets.ToArray()
            $out.wifi_signal_pct = Get-BenchNumber (Get-JsonValue $Live 'wifi_signal_pct') 0 100
        }
        'memory' {
            foreach ($name in @('pass', 'passes_min')) { $out[$name] = Get-BenchNumber (Get-JsonValue $Live $name) 0 $big }
            $pattern = Get-PlainText (Get-JsonValue $Live 'pattern') 40
            if ($pattern) { $pattern = ($pattern -replace '[^A-Za-z0-9 ._+/-]', '').Trim() }
            $out.pattern = Get-NullIfEmpty $pattern
            foreach ($name in @('gb_s', 'gb_tested', 'errors')) { $out[$name] = Get-BenchNumber (Get-JsonValue $Live $name) 0 $big }
        }
        'cpu' {
            foreach ($name in @('threads', 'units_per_s', 'errors')) { $out[$name] = Get-BenchNumber (Get-JsonValue $Live $name) 0 $big }
            $out.cpu_temp_c = Get-BenchNumber (Get-JsonValue $Live 'cpu_temp_c') -50 200
            $out.cpu_power_w = Get-BenchNumber (Get-JsonValue $Live 'cpu_power_w') 0 5000
            $out.cpu_clock_mhz = Get-BenchNumber (Get-JsonValue $Live 'cpu_clock_mhz') 0 100000
            $out.load = Get-BenchEnum (Get-JsonValue $Live 'load') @('vector', 'vector4', 'scalar')
        }
    }
    return $out
}

function ConvertTo-BenchProgress($Object) {
    # A test's progress file as the status passes it on: only the fields
    # PC Doctor knows, each checked; $null when it is not one.
    if (-not (Test-IsJsonObject $Object)) { return $null }
    $kind = Get-BenchEnum (Get-JsonValue $Object 'kind') @('check', 'disk', 'network', 'memory', 'cpu')
    if (-not $kind) { return $null }
    $done = Get-JsonValue $Object 'done'
    $done = ($done -is [bool]) -and $done
    $elapsed = Get-BenchWhole (Get-JsonValue $Object 'elapsed_s') 0 1e8
    if ($null -eq $elapsed) { $elapsed = [int64]0 }
    $out = [ordered]@{ v = 1; kind = $kind }
    $out.phase = Get-PlainText (Get-JsonValue $Object 'phase') 120
    $out.percent = Get-BenchNumber (Get-JsonValue $Object 'percent') 0 100
    $out.elapsed_s = $elapsed
    $out.remaining_s = Get-BenchWhole (Get-JsonValue $Object 'remaining_s') 0 1e8
    $out.live = ConvertTo-BenchLive -Kind $kind -Live (Get-JsonValue $Object 'live')
    $out.done = $done
    if ($done) {
        $out.outcome = Get-BenchEnum (Get-JsonValue $Object 'outcome') @('ok', 'stopped', 'error')
        $out.message = Get-PlainText (Get-JsonValue $Object 'message') 300
        $zip = Get-JsonValue $Object 'zip'
        $out.zip = $null
        if ($zip -is [string] -and $zip -cmatch '^PCDoctor-[A-Za-z0-9_.-]{1,100}\.zip\z') { $out.zip = $zip }
    }
    return $out
}

function Read-BenchProgress([string]$Path) {
    # A progress file, or $null (none yet, being replaced, or not one).
    if (-not $Path) { return $null }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.PSIsContainer -or $item.Length -gt 65536 -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $null }
        return ConvertTo-BenchProgress (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path, $benchUtf8)) -ErrorAction Stop)
    } catch { return $null }
}

function Format-BenchDuration($Seconds) {
    $minutes = [int][Math]::Ceiling([double]$Seconds / 60)
    if ($minutes -le 1) { return 'under a minute' }
    return "about $minutes minutes"
}

function Format-BenchProgressLine($Progress) {
    # "Sequential read, 40%, about 3 minutes left", or $null.
    if (-not $Progress -or -not $Progress.phase) { return $null }
    $text = [string]$Progress.phase
    if ($null -ne $Progress.percent) { $text += ", $([int]$Progress.percent)%" }
    if ($null -ne $Progress.remaining_s) { $text += ", $(Format-BenchDuration $Progress.remaining_s) left" }
    return $text
}

# ---- starting, following and stopping a job

function Get-BusyReason {
    # Why no test can start now, or $null: one check, test, upload, workup
    # or monitor at a time.
    if ($script:runningBenchJob) { return "$($script:runningBenchJob.label) is running. Stop it first, or wait until it is done." }
    if ($script:workupRun) { return 'A full bench workup is running.' }
    if ($script:monitorRun) { return 'The monitor is running. Stop it first.' }
    if ($script:checkRun) { return 'A check or test is still running, or its result is being sent.' }
    return $null
}

function Get-BenchScriptName([string]$Kind) {
    switch ($Kind) {
        'check' { return 'Collect-PCDoctor.ps1' }
        'disk' { return 'Test-PCDoctorDisk.ps1' }
        'network' { return 'Test-PCDoctorNetwork.ps1' }
        'memory' { return 'Test-PCDoctorMemory.ps1' }
        'workup' { return 'Collect-PCDoctor.ps1' }
    }
    return 'Watch-PCDoctor.ps1'
}

function Get-BenchRefusal([string]$Kind) {
    # Why this kind of test may not start from this copy, or $null. All but
    # the network test run as administrator, so never from files another
    # account could have changed; the network test not either.
    if ($script:openFolder -and ($Kind -eq 'network' -or $env:PCDOCTOR_NO_ELEVATE -ne '1')) {
        Write-LauncherLog "$Kind refused: other accounts can change $script:openFolder"
        return "Other accounts on this PC can change the files in $script:openFolder, so PC Doctor will not run its tests from there. Quit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents) and start it from there. Your data stays where it is."
    }
    $file = Join-Path $collectorDir (Get-BenchScriptName $Kind)
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return "This copy of PC Doctor is missing $file." }
    if ($Kind -eq 'workup' -and (Test-WorkupWindowOpen)) {
        Write-LauncherLog 'workup refused: an earlier workup still runs'
        return 'An earlier full bench workup is still running (it was started before PC Doctor last quit). Wait for it to end, then start the workup again.'
    }
    return $null
}

function Get-BenchLabel([string]$Mode, [hashtable]$Options) {
    $minutes = ''
    if ($Options.seconds) { $minutes = $(if ($Options.seconds -le 60) { '1 minute' } else { "$([int]($Options.seconds / 60)) minutes" }) }
    switch ($Mode) {
        'check' { return 'Check this PC' }
        'capture' { return 'Game capture' }
        'disk' { if ($Options.drive) { return "Disk test ($($Options.drive):, $([int]($Options.size_mb / 1024)) GB)" } else { return 'Disk test' } }
        'network' { if ($minutes) { return "Network test ($minutes)" } else { return 'Network test' } }
        'cpu' { if ($minutes) { return "CPU load test ($minutes)" } else { return 'CPU load test' } }
        'power' { if ($minutes) { return "Power test ($minutes)" } else { return 'Power test' } }
        'memory' { if ($Options.duration -eq 'Standard') { return 'Memory test (standard)' } else { return 'Memory test (quick)' } }
        'workup' { if ($Options.diagnose) { return 'PC diagnosis' } else { return 'Full bench workup' } }
        'monitor' { return 'Monitor this PC' }
    }
    return 'Test'
}

function New-BenchJob([string]$Id, [string]$Mode, [hashtable]$Options, [string]$Origin) {
    # A job as Watch-BenchJob follows it and Write-BenchStatus shows it.
    # Set one field at a time: the status and the busy check read id,
    # label and started from the moment it exists (CI, 2026-12-20: a job
    # whose label and start time read empty).
    $kind = $Mode
    if ($Mode -eq 'capture') { $kind = 'check' }
    $job = @{}
    $job['id'] = $Id
    $job['kind'] = $kind
    $job['mode'] = $Mode
    $job['options'] = $Options
    $job['label'] = [string](Get-BenchLabel -Mode $Mode -Options $Options)
    $job['origin'] = $Origin
    $job['started'] = [datetime]::Now
    $job['finished'] = $null
    $job['state'] = 'running'
    $job['error'] = ''
    $job['stopping'] = $false
    $job['runId'] = ''
    $job['result'] = ''
    foreach ($name in @('dir', 'progressFile', 'stopFile', 'plan', 'liveSession', 'livePath')) { $job[$name] = '' }
    foreach ($name in @('progress', 'steps', 'command', 'launch', 'process', 'exitedAt', 'tracker', 'exitCode')) { $job[$name] = $null }
    $job['before'] = @()
    return $job
}

function Get-BenchCommand($Job) {
    # What a job runs: Windows PowerShell's arguments (the script's own,
    # then the Test center's progress file and stop file when the script
    # takes them), whether as administrator, the kind of zip it saves and
    # its time limit in minutes (the buttons' limits).
    $o = $Job.options
    $command = @{ elevated = (Test-RunElevated); file = ''; arguments = ''; zipKind = 'check'; limit = 15 }
    $driver = $(if ($o.temps) { '-InstallTemperatureDriver' } else { '-NoTemperatureDriver' })
    switch ($Job.mode) {
        'check' { $command.file = 'Collect-PCDoctor.ps1'; $command.arguments = '-Mode Quick' }
        'capture' { $command.file = 'Collect-PCDoctor.ps1'; $command.arguments = "-Mode Capture -Seconds 300 -StartDelay 15 $driver"; $command.limit = 25 }
        'disk' {
            $command.file = 'Test-PCDoctorDisk.ps1'; $command.arguments = "-Drive $($o.drive) -SizeMB $($o.size_mb)"; $command.zipKind = 'disk'
            # Generous: writing a 4 GB file on a failing hard disk takes long.
            $command.limit = $(if ($o.size_mb -gt 1024) { 90 } else { 45 })
        }
        'network' {
            # No administrator rights needed, so Windows does not ask.
            $command.file = 'Test-PCDoctorNetwork.ps1'; $command.arguments = "-Seconds $($o.seconds)"; $command.zipKind = 'network'; $command.elevated = $false
            $command.limit = [int]($o.seconds / 60) + 15
        }
        'memory' {
            $command.file = 'Test-PCDoctorMemory.ps1'; $command.arguments = "-Duration $($o.duration)"; $command.zipKind = 'memory'
            # A slow PC with a lot of RAM takes long.
            $command.limit = $(if ($o.duration -eq 'Standard') { 600 } else { 180 })
        }
        'monitor' {
            # Twelve hours at most: hidden, a forgotten monitor must end.
            $command.file = 'Watch-PCDoctor.ps1'; $command.arguments = '-LiveUrl ' + $script:direct + $Job.livePath + " $driver -MaxSeconds 43200"; $command.zipKind = 'stress'
        }
        { $_ -eq 'cpu' -or $_ -eq 'power' } {
            # The monitor with its live page: it starts the test after 5
            # seconds, saves it as a run and quits (-ExitAfterTest).
            $test = $(if ($Job.mode -eq 'power') { 'Power' } else { 'Cpu' })
            $command.file = 'Watch-PCDoctor.ps1'; $command.zipKind = 'stress'
            $command.arguments = '-LiveUrl ' + $script:direct + $Job.livePath + " -LoadTest $test -LoadSeconds $($o.seconds) -ExitAfterTest -MaxSeconds $($o.seconds + 900) $driver"
            $command.limit = [int]($o.seconds / 60) + 15
        }
    }
    if ($Job.mode -eq 'workup') {
        $command.arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $PSScriptRoot 'PCDoctor-Tray.ps1') + '" -Workup "' + $Job.plan + '"'
        if ($Job.dir) { $command.arguments += ' -BenchJob "' + $Job.dir + '"' }
        return $command
    }
    # Windows PowerShell's own -NonInteractive (before -File): hidden,
    # nobody can answer a prompt, so one fails at once instead of waiting
    # for ever. The script's -NonInteractive follows its own arguments.
    $path = Join-Path $collectorDir $command.file
    $command.arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $path + '" ' + $command.arguments + ' -NonInteractive'
    if ($Job.dir -and (Test-ScriptTakesProgress -Path $path)) {
        $command.arguments += ' -ProgressJson "' + $Job.progressFile + '" -StopFile "' + $Job.stopFile + '"'
    }
    return $command
}

function Start-HiddenProcess([string]$Arguments, [bool]$Elevated, [switch]$InRunspace) {
    # Windows PowerShell with these arguments, from the collector's folder,
    # with no window. As administrator Windows asks first, and starting
    # waits for that answer, so it runs in a runspace of its own: this
    # window and the status go on meanwhile. Receive-HiddenProcess gets the
    # process when IsCompleted.
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $powershellExe
    $info.Arguments = $Arguments
    $info.WorkingDirectory = $collectorDir
    $info.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    if ($Elevated) {
        # Through Windows' "run as administrator": its question shows, the
        # process starts with its window hidden.
        $info.UseShellExecute = $true
        $info.Verb = 'runas'
    } else {
        # No console at all, not even a hidden one.
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
    }
    if (-not $Elevated -and -not $InRunspace) {
        # Nothing to wait for: started here and now (-InRunspace: the CI
        # check tries the runspace the elevated start uses).
        $answer = @{}
        try {
            $answer.process = [System.Diagnostics.Process]::Start($info)
        } catch {
            $answer.error = $_.Exception.Message
            $answer.cancelled = $false
        }
        return @{ answer = $answer }
    }
    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $runspace.ApartmentState = [System.Threading.ApartmentState]::STA
    $runspace.Open()
    $shell = [PowerShell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddScript({
            param($Info)
            try {
                return @{ process = [System.Diagnostics.Process]::Start($Info) }
            } catch {
                $problem = $_.Exception
                while ($problem.InnerException) { $problem = $problem.InnerException }
                # 1223: No in Windows' question.
                return @{ error = $problem.Message; cancelled = (($problem -is [System.ComponentModel.Win32Exception]) -and $problem.NativeErrorCode -eq 1223) }
            }
        }).AddArgument($info)
    return @{ shell = $shell; runspace = $runspace; handle = $shell.BeginInvoke() }
}

function Test-HiddenProcessReady($Launch) {
    # Whether Start-HiddenProcess has its answer (the Windows question was
    # answered, or nothing was asked).
    if ($Launch.answer) { return $true }
    return [bool]$Launch.handle.IsCompleted
}

function Receive-HiddenProcess($Launch) {
    # Start-HiddenProcess's answer: @{ process } or @{ error; cancelled }.
    if ($Launch.answer) {
        $answer = $Launch.answer
        if ($answer.process) { try { $null = $answer.process.Handle } catch { } }
        if ($answer.process -or $answer.error) { return $answer }
        return @{ error = 'it did not start'; cancelled = $false }
    }
    try {
        $answer = $Launch.shell.EndInvoke($Launch.handle) | Select-Object -First 1
        if ($null -ne $answer) { $answer = $answer.PSObject.BaseObject }
        if ($answer -is [hashtable] -and ($answer.process -or $answer.error)) {
            # Its handle kept now, or the exit code is lost once it ends.
            if ($answer.process) { try { $null = $answer.process.Handle } catch { } }
            return $answer
        }
        return @{ error = 'it did not start'; cancelled = $false }
    } catch {
        return @{ error = $_.Exception.Message; cancelled = $false }
    } finally {
        $Launch.shell.Dispose()
        $Launch.runspace.Dispose()
    }
}

function Start-BenchJob {
    # Starts a check or test hidden: for the window's buttons (Origin
    # 'window') and the Test center's requests ('app', with the request's
    # id as the job's). $Mode is its kind, or 'capture' (Game capture, a
    # check; only from the window). $Options are complete
    # (ConvertTo-BenchOptions or the window's dialogs).
    # Returns $null, or why it did not start.
    param([string]$Mode, [hashtable]$Options, [string]$Id = '', [string]$Origin = 'window')
    if ($script:state -ne 'running') { return 'PC Doctor''s server is not running. Start it again first.' }
    $busy = Get-BusyReason
    if ($busy) { return $busy }
    if (-not $Id) { $Id = [guid]::NewGuid().ToString() }
    $made = @(New-BenchJob -Id $Id -Mode $Mode -Options $Options -Origin $Origin)
    # CI (2026-12-20/24): the job read as if it had no label, start time or
    # tracker, which is what a list holding the job plus stray output looks
    # like. Keep the job itself and log anything else that came back.
    $job = $made | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('id') } | Select-Object -Last 1
    if ($made.Count -ne 1) {
        Write-LauncherLog ("test center: New-BenchJob gave {0} objects: {1}" -f $made.Count, (($made | ForEach-Object { if ($null -eq $_) { 'null' } else { $_.GetType().FullName + ': ' + (Get-PlainText ([string]$_) 80) } }) -join ' | '))
    }
    if (-not $job) { return 'PC Doctor could not set up the test.' }
    $refusal = Get-BenchRefusal -Kind $job.kind
    if ($refusal) { return $refusal }
    $system = 'C'
    if ($env:SystemDrive) { $system = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    if ($job.kind -eq 'disk') {
        if (-not $Options.drive) { $Options.drive = $system; $job.label = Get-BenchLabel -Mode $Mode -Options $Options }
        if ((Get-FixedDrives) -notcontains $Options.drive) { return "$($Options.drive): is not a drive of this PC that is ready to test." }
    }
    if ($job.kind -eq 'workup') {
        $drive = ''
        if ($Options.steps -contains 'disk') {
            $drive = $system
            if ((Get-FixedDrives) -notcontains $drive) { return 'The Windows drive is not ready to test, so the workup''s disk test cannot run. Leave out the disk step.' }
        }
        $job.plan = Get-WorkupPlan -QuickCheck ($Options.steps -contains 'check') -DiskDrive $drive -Network ($Options.steps -contains 'network') `
            -Cpu ($Options.steps -contains 'cpu') -CpuTemps ([bool]$Options.temps) -Memory ($Options.steps -contains 'memory')
        # Its steps show from the start, all waiting, while Windows asks
        # (Update-BenchSteps takes over once it runs).
        $pending = New-Object System.Collections.Generic.List[object]
        foreach ($step in (ConvertFrom-WorkupPlan -Plan $job.plan)) {
            $pending.Add([ordered]@{ id = $step.id; label = $step.label; state = 'pending'; run_id = $null; progress = $null })
        }
        $job.steps = $pending.ToArray()
    }
    if ($script:benchReady) {
        $job.dir = Join-Path $benchJobs $Id
        if (Test-Path -LiteralPath $job.dir) { return 'This test was started already.' }
        try { New-UserOnlyFolder $job.dir } catch { return "PC Doctor could not make the test's folder: $($_.Exception.Message)" }
        $job.progressFile = Join-Path $job.dir 'progress.json'
        $job.stopFile = Join-Path $job.dir 'stop'
    }
    if (@('cpu', 'power', 'monitor') -contains $job.kind) {
        # The monitor sends its readings to a live session on this server.
        try {
            $session = New-LiveSession $job.label
        } catch {
            Write-LauncherLog "monitor: no live session: $($_.Exception.Message)"
            return "PC Doctor could not start a live session: $($_.Exception.Message)"
        }
        $job.liveSession = [string]$session.id
        $job.livePath = [string]$session.samples_path
        if ($job.liveSession -cnotmatch '^[0-9a-f]{16}\z' -or $job.livePath -cnotmatch '^/api/live/[A-Za-z0-9_-]{16,128}/samples\z') {
            Write-LauncherLog 'monitor: the server gave an unexpected live session'
            return 'The server gave an unexpected live session.'
        }
    }
    $job.command = Get-BenchCommand -Job $job
    if (Test-Path -LiteralPath $collectorRuns) { $job.before = @(Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' | ForEach-Object { $_.FullName }) }
    if ($job.kind -eq 'workup') {
        foreach ($file in @($workupStopFile, $workupStateFile)) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    }
    if ($job.command.elevated) { $job.state = 'waiting_for_admin' }
    try {
        $job.launch = Start-HiddenProcess -Arguments $job.command.arguments -Elevated $job.command.elevated
    } catch {
        Write-LauncherLog "test center: $Mode did not start: $($_.Exception.Message)"
        return "It did not start: $($_.Exception.Message)"
    }
    $script:runningBenchJob = $job
    $script:workupSummary = $null
    Write-LauncherLog "test center: $Mode started from the $Origin (as administrator: $($job.command.elevated); live progress: $($job.command.arguments.Contains('-ProgressJson') -or ($job.kind -eq 'workup' -and [bool]$job.dir)))"
    Write-BenchStatus -Force
    Update-Menu
    return $null
}

function Connect-BenchJob($Job) {
    # Its process runs: followed as the buttons' runs always were.
    # Watch-Check uploads the zip, Watch-Monitor hands over the load
    # test's, Watch-Workup moves through the steps.
    if ($Job.kind -eq 'workup') {
        $steps = ConvertFrom-WorkupPlan -Plan $Job.plan
        foreach ($step in $steps) {
            $step.status = 'waiting'
            $step.headline = ''
            $step.runId = ''
            $step.shareKey = ''
            $step.progress = ''
            $step.lastProgress = $null
            if ($Job.dir) { $step.progress = Join-Path $Job.dir "progress-$($step.id).json" }
        }
        $script:workupRun = @{ steps = $steps; index = -1; process = $Job.process; before = $Job.before; started = Get-Date; stopping = $Job.stopping; job = $null; quietSince = $null; bench = $Job }
        $Job.tracker = $script:workupRun
        Start-WorkupStep
    } elseif (@('cpu', 'power', 'monitor') -contains $Job.kind) {
        $seen = @()
        if (Test-Path -LiteralPath $collectorRuns) { $seen = @(Get-ChildItem -LiteralPath $collectorRuns -Filter 'PCDoctor-stress-*.zip' | ForEach-Object { $_.FullName }) }
        $script:monitorRun = @{ process = $Job.process; session = $Job.liveSession; seen = $seen; started = Get-Date; bench = $Job }
        $Job.tracker = $script:monitorRun
        # The live page opens from this window, never from the
        # administrator side: for the window's buttons, and for the
        # power test, whose graphics load runs on that page.
        if ($Job.origin -eq 'window' -or $Job.kind -eq 'power') { Start-Process "$script:url/live/$($Job.liveSession)" }
    } else {
        $script:checkRun = @{ before = $Job.before; started = Get-Date; limit = $Job.command.limit; zip = $null; size = -1; upload = $null; kind = $Job.command.zipKind; lastSign = Get-Date; progress = $Job.progressFile; bench = $Job }
        $Job.tracker = $script:checkRun
    }
}

function Update-BenchSteps($Job) {
    # A workup's steps as the status shows them, and the running step's
    # progress as the job's.
    $w = $Job.tracker
    if (-not $w) { return }
    $list = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($step in $w.steps) {
        $state = switch ([string]$step.status) {
            'waiting' { 'pending' }
            'running' { 'running' }
            'passed' { 'passed' }
            'skipped' { 'skipped' }
            default { 'failed' }
        }
        if ($state -eq 'running' -and $step.progress) {
            $read = Read-BenchProgress $step.progress
            if ($read) { $step.lastProgress = $read }
            $current = $step.lastProgress
        }
        $list.Add([ordered]@{ id = $step.id; label = $step.label; state = $state; run_id = (Get-NullIfEmpty $step.runId); progress = $step.lastProgress })
    }
    $Job.steps = $list.ToArray()
    $Job.progress = $current
}

function Get-BenchEndProblem($Job) {
    # Why a job that ended has no result, in the test's own words if it said.
    if ($Job.progress -and $Job.progress.message) { return "It ended without a result: $($Job.progress.message)" }
    return 'It ended without a result.'
}

function Watch-BenchJob {
    # Every second, after Watch-Check and Watch-Workup: the running job's
    # start, state, progress and end.
    $job = $script:runningBenchJob
    if (-not $job) { return }
    if ($job -isnot [hashtable]) {
        Write-LauncherLog ("test center: the running job is a {0}, not a job; dropped" -f $job.GetType().FullName)
        $script:runningBenchJob = $null
        return
    }
    if ($job.launch) {
        if (-not (Test-HiddenProcessReady $job.launch)) {
            # Nobody answered the Windows question for 15 minutes.
            if (((Get-Date) - $job.started).TotalMinutes -gt 15) {
                Write-LauncherLog "test center: $($job.mode) not started: the Windows question had no answer"
                try { [void]$job.launch.shell.BeginStop($null, $null) } catch { }
                $job.launch = $null
                Complete-BenchJob -Job $job -State 'failed' -Problem 'Nobody answered the Windows question within 15 minutes.'
                # The question can still be answered later, and Windows then
                # starts it with nobody following it: it stops at once.
                if ($job.stopFile) { try { [System.IO.File]::WriteAllText($job.stopFile, 'stop') } catch { } }
                if ($job.kind -eq 'workup') { try { Set-Content -LiteralPath $workupStopFile -Value 'stop' -Encoding ASCII -ErrorAction Stop } catch { } }
            }
            return
        }
        $answer = Receive-HiddenProcess $job.launch
        $job.launch = $null
        if (-not $answer.process) {
            Write-LauncherLog "test center: $($job.mode) did not start: $($answer.error)"
            $why = "It did not start: $(Get-PlainText ([string]$answer.error) 200)"
            if ($answer.cancelled) { $why = 'Windows did not get permission to run it as administrator (No was chosen in the Windows question).' }
            Complete-BenchJob -Job $job -State 'failed' -Problem $why
            return
        }
        $job.process = $answer.process
        $job.state = 'running'
        $processId = 0
        try { $processId = $job.process.Id } catch { }
        Write-LauncherLog "test center: $($job.mode) running (process $processId)"
        # Stop was asked while Windows asked: it stops as soon as it starts.
        if ($job.stopping -and $job.stopFile) { try { [System.IO.File]::WriteAllText($job.stopFile, 'stop') } catch { } }
        Connect-BenchJob $job
        Update-Menu
        return
    }
    # Never followed (Connect-BenchJob): $null would equal an empty
    # $script:checkRun below, and the job would wait for ever (busy).
    if (-not $job.tracker) {
        Write-LauncherLog "test center: $($job.mode) was not followed yet; following it now"
        Connect-BenchJob $job
        if (-not $job.tracker) { Complete-BenchJob -Job $job -State 'failed' -Problem 'PC Doctor lost track of it.'; return }
    }
    # A process that cannot be asked counts as running: the time limits
    # still end it.
    $alive = $true
    if ($job.process) { try { $alive = -not $job.process.HasExited } catch { } }
    if (-not $alive -and -not $job.exitedAt) {
        $job.exitedAt = Get-Date
        try { $job.exitCode = $job.process.ExitCode } catch { }
        Write-LauncherLog "test center: $($job.mode) process ended (exit code $($job.exitCode))"
    }
    if ($job.kind -eq 'workup') { Update-BenchSteps $job }
    else {
        $read = Read-BenchProgress $job.progressFile
        if ($read) { $job.progress = $read }
    }
    $tracker = $job.tracker
    # A test that said how it ended is believed: Stop clicked while its
    # whole result was being sent does not make that result "stopped".
    $stopped = $job.stopping
    if ($job.progress -and $job.progress.done) { $stopped = ($job.progress.outcome -eq 'stopped') }
    if ($job.kind -eq 'workup') {
        if ([object]::ReferenceEquals($script:workupRun, $tracker)) {
            # A step is alive while the workup process is: the process
            # itself ends a step at twice its limit.
            $run = $script:checkRun
            if ($alive -and $run -and $run.workup -and -not $run.zip -and $run.progress) { $run.lastSign = Get-Date; $run.seen = $true }
            $job.state = $(if ($run -and $run.upload) { 'uploading' } else { 'running' })
        } else {
            # Stopped: a step was cut short or not run. Stop clicked while
            # the last step's result was being sent changed nothing.
            $cut = @($job.steps | Where-Object { $_.state -eq 'skipped' -or ($_.progress -and $_.progress.outcome -eq 'stopped') }).Count -gt 0
            Complete-BenchJob -Job $job -State $(if ($job.stopping -and $cut) { 'stopped' } else { 'done' })
            return
        }
    } elseif (@('cpu', 'power', 'monitor') -contains $job.kind) {
        $run = $script:checkRun
        $sending = $run -and [object]::ReferenceEquals($run.bench, $job)
        if ([object]::ReferenceEquals($script:monitorRun, $tracker) -or $sending) {
            $job.state = $(if ($sending -and $run.upload) { 'uploading' } else { 'running' })
        } elseif ($job.runId) {
            Complete-BenchJob -Job $job -State $(if ($stopped) { 'stopped' } else { 'done' })
            return
        } elseif ($job.result -eq 'unsent') {
            Complete-BenchJob -Job $job -State 'failed' -Problem 'The load test ran, but sending its result to PC Doctor failed. Drop its zip (in app\collector\runs) on the Runs page.'
            return
        } elseif ($stopped) {
            Complete-BenchJob -Job $job -State 'stopped'
            return
        } elseif ($job.kind -eq 'monitor' -and $job.progress -and $job.progress.done -and $job.progress.outcome -ne 'error') {
            Complete-BenchJob -Job $job -State 'done'
            return
        } else {
            # Ended without saying it was done: killed, or it failed.
            Complete-BenchJob -Job $job -State 'failed' -Problem (Get-BenchEndProblem $job)
            return
        }
    } else {
        if ([object]::ReferenceEquals($script:checkRun, $tracker)) {
            if ($tracker.upload) { $job.state = 'uploading' }
            elseif ($alive) {
                # Alive: not given up for a quiet spell (the limits still count).
                if (-not $tracker.zip -and $tracker.progress) { $tracker.lastSign = Get-Date; $tracker.seen = $true }
            } elseif (-not $tracker.zip -and ((Get-Date) - $job.exitedAt).TotalSeconds -gt 20) {
                # Ended without a zip (a test writes its zip before it ends).
                Write-LauncherLog "test center: $($job.mode) ended without a result zip"
                $script:checkRun = $null
                $job.result = 'none'
            }
        }
        if (-not [object]::ReferenceEquals($script:checkRun, $tracker)) {
            if ($job.runId) {
                Complete-BenchJob -Job $job -State $(if ($stopped) { 'stopped' } else { 'done' })
            } elseif ($job.result -eq 'unsent') {
                Complete-BenchJob -Job $job -State 'failed' -Problem 'The test ran, but sending its result to PC Doctor failed. Drop its zip (in app\collector\runs) on the Runs page.'
            } elseif ($stopped -and $job.progress -and $job.progress.done) {
                Complete-BenchJob -Job $job -State 'stopped'
            } else {
                Complete-BenchJob -Job $job -State 'failed' -Problem (Get-BenchEndProblem $job)
            }
            return
        }
    }
    if ($script:ui -and -not $script:quitting) { $script:ui.checkNote.Text = Get-BenchNote }
}

function Complete-BenchJob {
    # A job is over: into the history (newest first, ten at most), still
    # shown as the status's job until the next one starts. Its stop file
    # goes (the tests never delete it).
    param($Job, [string]$State, [string]$Problem = '')
    $Job.state = $State
    $Job.error = $Problem
    $Job.finished = Get-Date
    if ($Job.dir) {
        try { [System.IO.File]::WriteAllText((Join-Path $Job.dir 'finished'), $State) } catch { }
        if ($Job.stopFile) { Remove-Item -LiteralPath $Job.stopFile -Force -ErrorAction SilentlyContinue }
    }
    $script:benchHistory.Insert(0, [ordered]@{
            id = $Job.id; kind = $Job.kind; label = $Job.label; finished_at = (Format-BenchTime $Job.finished); state = $State
            run_id = (Get-NullIfEmpty $Job.runId); run_url = $(if ($Job.runId) { "/runs/$($Job.runId)" } else { $null })
        })
    while ($script:benchHistory.Count -gt 10) { $script:benchHistory.RemoveAt(10) }
    if ([object]::ReferenceEquals($script:runningBenchJob, $Job)) { $script:runningBenchJob = $null }
    $script:benchLast = $Job
    Write-LauncherLog "test center: $($Job.mode) $State$(if ($Problem) { " ($Problem)" })"
    Write-BenchStatus -Force
    Update-Menu
}

function Add-BenchRefused([string]$Id, [string]$Kind, [string]$Problem) {
    # A start request that was refused: a failed job in the status and its
    # history, so the Test center can say why.
    $job = @(New-BenchJob -Id $Id -Mode $Kind -Options @{} -Origin 'app') | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('id') } | Select-Object -Last 1
    Complete-BenchJob -Job $job -State 'failed' -Problem $Problem
}

function Stop-BenchJob {
    # Stops the running job as Q in its window once did: the test ends
    # early and keeps its result so far, which is still sent; a workup runs
    # no further step. No question here: the window and the Test center ask.
    $job = $script:runningBenchJob
    if (-not $job -or $job.stopping) { return }
    $job.stopping = $true
    if ($job.stopFile) { try { [System.IO.File]::WriteAllText($job.stopFile, 'stop') } catch { Write-LauncherLog "test center: stop file not written: $($_.Exception.Message)" } }
    if ($job.kind -eq 'workup') {
        try { Set-Content -LiteralPath $workupStopFile -Value 'stop' -Encoding ASCII -ErrorAction Stop } catch { Write-LauncherLog "workup: stop file not written: $($_.Exception.Message)" }
        if ($script:workupRun) { $script:workupRun.stopping = $true }
    }
    Write-LauncherLog "test center: stop asked for $($job.mode)"
    Write-BenchStatus -Force
    Update-Menu
}

function Confirm-BenchStop {
    # The window's Stop button.
    $job = $script:runningBenchJob
    if (-not $job) { return }
    if ($job.kind -eq 'workup') { Stop-Workup; return }
    $sure = [System.Windows.Forms.MessageBox]::Show(
        "Stop $($job.label)?`n`nIt ends early and keeps what it measured so far, which is sent to PC Doctor as usual.",
        'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($sure -eq [System.Windows.Forms.DialogResult]::Yes -and [object]::ReferenceEquals($script:runningBenchJob, $job)) { Stop-BenchJob }
}

function Invoke-BenchRequest($Request) {
    if ($Request.ignore) { Write-LauncherLog "test center: request ignored ($($Request.error))"; return }
    if ($Request.action -ceq 'stop') {
        if ($script:runningBenchJob) { Stop-BenchJob } else { Write-LauncherLog 'test center: stop asked with nothing running' }
        return
    }
    if (-not $Request.ok) {
        Write-LauncherLog "test center: request refused ($($Request.error))"
        if ($Request.kind) { Add-BenchRefused -Id $Request.id -Kind $Request.kind -Problem "PC Doctor refused the request: $($Request.error)." }
        return
    }
    $problem = Start-BenchJob -Mode $Request.kind -Options $Request.options -Id $Request.id -Origin 'app'
    if ($problem) { Add-BenchRefused -Id $Request.id -Kind $Request.kind -Problem $problem }
}

function Watch-Requests {
    # Every second: the Test center's requests (<id>.json; the server's
    # .<id>.tmp files are not read), oldest first, each read once and
    # deleted. Only a request written in the last 2 minutes is acted on.
    if (-not $script:benchReady) { return }
    $now = (Get-Date).ToUniversalTime()
    $files = @(Get-ChildItem -LiteralPath $benchRequests -Filter '*.json' -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -cmatch '^[A-Za-z0-9_-]{1,80}\.json\z' } | Sort-Object LastWriteTimeUtc | Select-Object -First 10)
    foreach ($file in $files) {
        $text = ''
        $old = [Math]::Abs(($now - $file.LastWriteTimeUtc).TotalMinutes) -gt 2
        try {
            if ($file.Length -le 4096 -and -not ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { $text = [System.IO.File]::ReadAllText($file.FullName, $benchUtf8) }
        } catch {
            # Still being written: the next second, unless it is old.
            if (-not $old) { continue }
        }
        Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
        if ($old) { Write-LauncherLog "test center: request $($file.Name) ignored (not written in the last 2 minutes)"; continue }
        Invoke-BenchRequest (ConvertFrom-BenchRequest -Text $text -Now $now)
    }
}

function ConvertTo-BenchJobStatus($Job) {
    if (-not $Job) { return $null }
    return [ordered]@{
        id = $Job.id; kind = $Job.kind; label = $Job.label; started_at = (Format-BenchTime $Job.started); state = $Job.state
        progress = $Job.progress; run_id = (Get-NullIfEmpty $Job.runId); run_url = $(if ($Job.runId) { "/runs/$($Job.runId)" } else { $null })
        error = (Get-NullIfEmpty $Job.error); steps = $Job.steps
    }
}

function Write-BenchStatus([switch]$Force) {
    # status.json for the server: every second while busy, every 5 seconds
    # otherwise (the server calls a status older than 15 seconds gone),
    # written whole and then swapped in, never half written.
    if (-not $script:benchReady) { return }
    $busy = [bool](Get-BusyReason)
    $every = $(if ($busy) { 0.9 } else { 4.9 })
    if (-not $Force -and ((Get-Date) - $script:benchStatusAt).TotalSeconds -lt $every) { return }
    $script:benchStatusAt = Get-Date
    $shown = $script:runningBenchJob
    if (-not $shown) { $shown = $script:benchLast }
    $temporary = "$benchStatusFile.tmp"
    try {
        $status = [ordered]@{
            v = 1
            updated_at = (Format-BenchTime (Get-Date))
            app_version = $(if ($script:version) { $script:version } else { '0.0.0' })
            busy = $busy
            job = (ConvertTo-BenchJobStatus $shown)
            history = $script:benchHistory.ToArray()
        }
        [System.IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $status -Depth 12 -Compress), $benchUtf8)
        if (-not (Test-Path -LiteralPath $benchStatusFile)) { [System.IO.File]::Move($temporary, $benchStatusFile) }
        else {
            try { [System.IO.File]::Replace($temporary, $benchStatusFile, $null) }
            catch {
                # Replace needs to delete the old file, which fails while the
                # server has it open (CI, 2026-12-24: the status stayed at
                # its first write). Copying over it only needs write access;
                # a read caught half way is refused by the server and the
                # next second's write is whole again.
                [System.IO.File]::Copy($temporary, $benchStatusFile, $true)
                Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        if (((Get-Date) - $script:benchStatusErrorAt).TotalSeconds -ge 60) {
            $script:benchStatusErrorAt = Get-Date
            Write-LauncherLog "test center: status.json not written: $($_.Exception.Message)"
        }
        $script:benchStatusAt = [datetime]::MinValue
    }
}

function Get-BenchNote {
    # The window's line for the running job, or $null.
    $job = $script:runningBenchJob
    if (-not $job) { return $null }
    if ($job.state -eq 'waiting_for_admin') { return "$($job.label): waiting for Windows to allow it. Answer Yes in the Windows question." }
    if ($job.kind -eq 'workup' -and $script:workupRun) { $text = Get-WorkupNote }
    elseif ($job.state -eq 'uploading') { $text = "$($job.label): sending the result to PC Doctor ..." }
    else {
        $line = Format-BenchProgressLine $job.progress
        if (-not $line) { $line = 'running in the background' }
        $text = "$($job.label): $line."
        if ($job.stopping) { $text += ' Stopping ...' }
    }
    if (Test-DiagnoseJob $job) { return "$text $(Get-DiagnoseNote)" }
    return "$text Follow it live in the Test center."
}

function Watch-EventLogs {
    # "Save event logs" runs hidden: its folder opens when it is done.
    $run = $script:eventLogs
    if (-not $run) { return }
    if ($run.launch) {
        if (-not (Test-HiddenProcessReady $run.launch)) { return }
        $answer = Receive-HiddenProcess $run.launch
        $run.launch = $null
        if (-not $answer.process) { $script:eventLogs = $null; Write-LauncherLog "event logs: did not start: $($answer.error)"; return }
        $run.process = $answer.process
        return
    }
    $ended = $true
    try { $ended = $run.process.HasExited } catch { $ended = ((Get-Date) - $run.started).TotalMinutes -gt 30 }
    if (-not $ended) { return }
    $script:eventLogs = $null
    $folder = Get-ChildItem -LiteralPath $collectorRuns -Directory -Filter 'PCDoctor-eventlogs-*' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $run.started.AddSeconds(-5) } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($folder) { Start-Process explorer.exe -ArgumentList "`"$($folder.FullName)`"" }
    else { Write-LauncherLog 'event logs: no folder was saved' }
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
    if ($script:installed) {
        # Installed with Setup: removed like any other program, by its
        # uninstaller, which closes PC Doctor, removes the program and its
        # shortcuts and asks about the data (default: keep it).
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "PC Doctor was installed with its Setup, so it is removed like any other program: Settings > Apps > Installed apps > PC Doctor > Uninstall.`n`nStart the uninstaller now? It closes PC Doctor, removes the program and its shortcuts, then asks whether to delete your data too (your account, runs, photos, work log and settings in $homeDir). If you say no there, the data stays for a later install.`n`nTo keep a copy of the work log, use Work log > Back up in the dashboard first.",
            'Remove PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question,
            [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $uninstaller = Get-ChildItem -LiteralPath $bundle -Filter 'unins*.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($uninstaller) { Start-Process -FilePath $uninstaller.FullName }
        else { Start-Process 'ms-settings:appsfeatures' }
        return
    }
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
        $script:ui.bench.Enabled = $running
        $busy = [bool](Get-BusyReason)
        $job = $script:runningBenchJob
        # Left on even when the folder is open to others: a click says why.
        # While a diagnosis runs, its button shows it in the Test center.
        $diagnosing = Test-DiagnoseJob $job
        $script:ui.diagnose.Enabled = $running -and ($diagnosing -or -not $busy)
        $script:ui.diagnose.Text = if ($diagnosing) { 'Show the diagnosis' } else { 'Diagnose this PC' }
        $script:ui.quick.Enabled = $running -and -not $busy
        $script:ui.capture.Enabled = $running -and -not $busy
        $script:ui.memory.Enabled = $running -and -not $busy
        $script:ui.disk.Enabled = $running -and -not $busy
        $script:ui.network.Enabled = $running -and -not $busy
        $script:ui.loadTest.Enabled = $running -and -not $busy
        # The workup button is also its Stop button.
        $working = [bool]$script:workupRun -or ($job -and $job.kind -eq 'workup')
        $stopping = $job -and $job.stopping
        $script:ui.workup.Enabled = $running -and (($working -and -not $stopping) -or -not $busy)
        $script:ui.workup.Text = if ($working -and $stopping) { 'Stopping after this step ...' } elseif ($working -and $diagnosing) { 'Stop the diagnosis' } elseif ($working) { 'Stop the workup' } else { 'Full bench workup' }
        # One Stop for every other test, which runs hidden.
        $script:ui.stop.Visible = $job -and -not $working
        $script:ui.stop.Enabled = -not $stopping
        $script:ui.stop.Text = if ($stopping) { 'Stopping ...' } else { 'Stop the test' }
        $monitoring = [bool]$script:monitorRun
        # A workup runs its own load test: no monitor beside it.
        $script:ui.monitor.Enabled = $running -and ($monitoring -or -not $busy)
        $script:ui.monitor.Text = if ($monitoring) { 'Show the live page' } else { 'Monitor this PC' }
        $script:ui.monitorNote.Text = if ($monitoring -and $script:monitorRun.orphaned) { 'PC Doctor restarted, so the live page ended. Stop the test, then start it again.' }
            elseif ($monitoring) { 'The monitor runs in the background: Show the live page for its readings, Stop the test to end it.' }
            else { $script:monitorIdleNote }
        $last = $script:benchLast
        $script:ui.checkNote.Text = if ($job) { Get-BenchNote }
            elseif ($script:checkRun -and $script:checkRun.upload) { 'Sending the result to PC Doctor. The diagnosis opens in your browser in a moment.' }
            elseif ($script:checkRun) { 'A result is being picked up ...' }
            elseif ($last -and $last.error -and $last.origin -eq 'window') { "$($last.label): $($last.error)" }
            elseif ($script:diagnoseProblem) { "Diagnose this PC did not start: $script:diagnoseProblem" }
            elseif ($script:workupSummary) { $script:workupSummary }
            elseif ($script:lastCheck) { "Last check: $script:lastCheck" }
            else { $script:checkIdleNote }
        $script:ui.restart.Visible = $down
        $script:ui.lan.Checked = $lan
        $addresses = @()
        if ($lan -and $running) { $addresses = @(Get-LanAddresses) }
        $script:ui.address.Visible = $lan -and $running
        $script:ui.address.Text = if ($addresses) { "On the other PC or phone, open  $($addresses -join '   ')  in its browser." } else { 'No network address found. Is this PC connected?' }
        $script:ui.copy.Visible = $lan -and $running -and [bool]$addresses
        $public = @()
        if ($lan -and $running) { $public = @(Get-PublicNetworks) }
        $script:ui.lanWarn.Visible = [bool]$public
        if ($public) {
            $script:ui.lanWarn.Text = "Windows treats the network `"$($public[0])`" as public, so it keeps other PCs out. If it is your home or shop network: open Settings > Network & internet, then Wi-Fi or Ethernet, then this network's properties, and set Network profile type to Private network."
        }
        $script:ui.startup.Checked = $startup
        $script:ui.updates.Checked = [bool]$script:settings.checkUpdates
        $newer = [bool]$script:update -and [bool]$script:settings.checkUpdates
        $script:ui.updateNote.Visible = $newer
        $script:ui.update.Visible = $newer
        $script:ui.updateNote.Text = if (-not $newer) { '' }
            elseif ($script:installed) { "PC Doctor $($script:update.version) is out (this is $script:version). Download its Setup from the release page and run it: it closes PC Doctor, updates it and keeps your data." }
            else { "PC Doctor $($script:update.version) is out (this is $script:version). Download the zip from the release page, Quit this one, unzip the new one and start it: your data stays." }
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
    # A newer release (Watch-Updates): a line and a button that opens its page.
    $ui.updateNote = New-Text '' 9 $false
    $ui.updateNote.ForeColor = New-Colour 255 196 92
    $ui.updateNote.Visible = $false
    $ui.update = New-Button 'Download the update' $false
    $ui.update.Visible = $false
    $ui.update.add_Click({ Invoke-Safely { if ($script:update) { Start-Process $script:update.url } } })
    # The browser opens by itself at the start. The main button runs the
    # whole diagnosis by itself (Start-Diagnosis); Check this PC, the quick
    # one, is beside Game capture under it.
    $ui.diagnose = New-Button 'Diagnose this PC' $true
    $ui.diagnose.add_Click({ Invoke-Safely { $null = Start-Diagnosis } })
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
    # Several tests in a row, by themselves (and its Stop).
    $ui.workup = New-Button 'Full bench workup' $false
    $ui.workup.add_Click({ Invoke-Safely { Start-Workup } })
    # Every other test's Stop, shown while one runs.
    $ui.stop = New-Button 'Stop the test' $false
    $ui.stop.Visible = $false
    $ui.stop.add_Click({ Invoke-Safely { Confirm-BenchStop } })
    $ui.openRow = New-Object System.Windows.Forms.FlowLayoutPanel
    $ui.openRow.AutoSize = $true
    $ui.openRow.Margin = (New-Pad 0 0 0 0)
    $ui.open = New-Button 'Open PC Doctor' $false
    $ui.open.Width = Px 186
    $ui.open.add_Click({ Invoke-Safely { Open-Dashboard } })
    # Every test with its live numbers, in the browser.
    $ui.bench = New-Button 'Open the Test center' $false
    $ui.bench.Width = Px 186
    $ui.bench.Margin = (New-Pad 8 0 0 8)
    $ui.bench.add_Click({ Invoke-Safely { Start-Process "$script:url/bench" } })
    $ui.openRow.Controls.Add($ui.open)
    $ui.openRow.Controls.Add($ui.bench)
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
    $ui.checkNote = New-Text $script:checkIdleNote 9 $true
    $ui.folderWarn = New-Text '' 9 $false
    $ui.folderWarn.ForeColor = New-Colour 255 196 92
    $ui.folderWarn.Visible = [bool]$script:openFolder
    if ($script:openFolder) {
        $ui.folderWarn.Text = "Other accounts on this PC can change the files in $script:openFolder, so the checks and tests will not run. Quit, move the PCDoctor folder into your own folders (for example Documents) and start it from there."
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
    $ui.updates = New-Check $(if ($script:version) { "Check for updates (this is version $script:version)" } else { 'Check for updates' })
    $ui.updates.add_Click({ Invoke-Safely { Switch-UpdateCheck } })

    $links = New-Object System.Windows.Forms.FlowLayoutPanel
    $links.AutoSize = $true
    $links.Margin = (New-Pad 0 10 0 10)
    $folderLink = New-Link 'Open the data folder'
    $folderLink.add_LinkClicked({ Invoke-Safely { Start-Process explorer.exe -ArgumentList "`"$homeDir`"" } })
    $logLink = New-Link 'Open the log'
    $logLink.add_LinkClicked({ Invoke-Safely { Open-Logs } })
    # Screen, keyboard, speakers, microphone and camera checks in the browser.
    $deviceLink = New-Link 'Device tests'
    $deviceLink.add_LinkClicked({ Invoke-Safely { Start-Process "$script:url/device-tests" } })
    $links.Controls.Add($deviceLink)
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
    foreach ($control in @($title, $ui.status, $ui.updateNote, $ui.update, $ui.folderWarn, $ui.diagnose, $ui.checkRow, $ui.workup, $ui.checkNote, $ui.stop, $ui.testRow, $ui.toolsRow, $ui.monitorRow, $ui.monitorNote, $ui.openRow, $ui.restart, $ui.lan, $ui.address, $ui.copy, $ui.lanWarn, $ui.startup, $ui.updates, $links, $ui.quit, $hint, $removeLink)) {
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
    if ($script:quitEvent -and $script:quitEvent.WaitOne(0)) {
        # PC Doctor's Setup or uninstaller is about to replace or remove
        # this copy (Close-PCDoctor in launcher\installer\PCDoctor.iss).
        Write-LauncherLog 'quit: Setup asked PC Doctor to quit (an update or removal)'
        Exit-Tray
        return
    }
    if ($script:diagnoseEvent -and $script:diagnoseEvent.WaitOne(0)) {
        # PC Doctor was started again with -Diagnose (Setup's tick box).
        Write-LauncherLog 'diagnose: asked by a second start'
        $script:diagnosePending = $true
        Show-Window
    }
    if ($script:diagnosePending -and $script:state -eq 'running') {
        # Once the server answers (Setup's "Diagnose this PC now").
        $script:diagnosePending = $false
        $null = Start-Diagnosis -Auto
    }
    Watch-Updates
    if ($script:state -eq 'running') { Watch-Requests; Watch-Monitor; Watch-Check; Watch-Workup }
    # The Test center: the running job, the event logs, the status file.
    Watch-BenchJob
    Watch-EventLogs
    Write-BenchStatus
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
            # A diagnosis opens the Test center instead (Start-Diagnosis).
            if (-not $Background -and -not $script:openedOnce -and -not $script:diagnosePending) { Open-Dashboard }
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
$script:bundleOnNetwork = Test-BundleOnNetwork
if ($script:bundleOnNetwork) { Write-LauncherLog 'folder: on a network drive, so the tests run without administrator rights' }


function Test-CheckWindowVisible($Process) {
    # A window someone could see: a process can own an invisible top-level
    # window (an input method's, say) with a non-zero MainWindowHandle.
    $handle = [IntPtr]::Zero
    try { $handle = $Process.MainWindowHandle } catch { return $false }
    if ($handle -eq [IntPtr]::Zero) { return $false }
    if (-not ('PCDoctorCheck.Window' -as [type])) {
        Add-Type -Namespace 'PCDoctorCheck' -Name 'Window' -MemberDefinition '[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr hWnd);'
    }
    return [PCDoctorCheck.Window]::IsWindowVisible($handle)
}

# What Open-Page would have opened in the browser, for the CI check.
$script:checkOpened = New-Object System.Collections.Generic.List[string]

if ($Check) {
    Write-Host "folder open to other accounts: $(if ($script:openFolder) { $script:openFolder } else { 'no' })"
    Write-Host "version: $(if ($script:version) { $script:version } else { 'unknown' }); installed by Setup: $(if ($script:installed) { 'yes' } else { 'no' })"
    $failures = New-Object System.Collections.Generic.List[string]
    # Before the server starts: it is told where the bench folder is.
    Initialize-BenchFolder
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
        # The update check: the version of this copy, comparing versions,
        # and choosing the release from a made-up answer from GitHub.
        if (-not $script:version) { $failures.Add('VERSION.txt gives no version, so the update check never runs') }
        foreach ($case in @(@('1.10.0', '1.9.0', 1), @('1.0', '1.0.0', 0), @('0.9.9', '1.0.0', -1), @('2.0.0', '10.0.0', -1), @('1.0.1', '1.0.0', 1), @('1.0.10', '1.0.9', 1), @('01.0', '1.0', 0))) {
            $got = Compare-Version $case[0] $case[1]
            if ($got -ne $case[2]) { $failures.Add("Compare-Version $($case[0]) $($case[1]) gave $got, not $($case[2])") }
        }
        $page = 'https://github.com/HU3YN/PC-Doctor/releases/tag/'
        $answer = ConvertFrom-Json -InputObject (@(
                '[{"tag_name":"dashboard-v3.0.0","draft":true,"prerelease":false,"html_url":"' + $page + 'dashboard-v3.0.0"},'
                '{"tag_name":"dashboard-v2.0.0","draft":false,"prerelease":true,"html_url":"' + $page + 'dashboard-v2.0.0"},'
                '{"tag_name":"collector-v9.0.0","draft":false,"prerelease":false,"html_url":"' + $page + 'collector-v9.0.0"},'
                '{"tag_name":"dashboard-v1.20.0","draft":false,"prerelease":false,"html_url":"https://example.com/dashboard-v1.20.0"},'
                '{"tag_name":"dashboard-v1.30.0","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.0.1"},'
                '{"tag_name":"dashboard-v1.0.0-rc1","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.0.0-rc1"},'
                '{"tag_name":"dashboard-v1.10.0","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.10.0"},'
                '{"tag_name":"dashboard-v1.9.0","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.9.0"},'
                '{"tag_name":"dashboard-v1.2.0-beta","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.2.0-beta"}]'
            ) -join '')
        $newer = Select-NewerRelease -Releases $answer -Current '1.0.0'
        if (-not $newer -or $newer.version -ne '1.10.0' -or $newer.url -ne "${page}dashboard-v1.10.0") { $failures.Add("the update check chose '$($newer.version) $($newer.url)' over 1.0.0, not 1.10.0") }
        foreach ($current in @('1.10.0', '1.10', '1.11.0')) {
            $newer = Select-NewerRelease -Releases $answer -Current $current
            if ($newer) { $failures.Add("the update check offered $($newer.version) to $current") }
        }
        if (Select-NewerRelease -Releases (ConvertFrom-Json -InputObject '[]') -Current '1.0.0') { $failures.Add('the update check found a release in an empty list') }
        $one = ConvertFrom-Json -InputObject ('{"tag_name":"dashboard-v1.0.1","draft":false,"prerelease":false,"html_url":"' + $page + 'dashboard-v1.0.1"}')
        if ((Select-NewerRelease -Releases $one -Current '1.0.0').version -ne '1.0.1') { $failures.Add('the update check missed the only release') }
        # The window's line and button for a newer release, and the setting.
        $script:update = @{ version = '9.9.9'; url = "${page}dashboard-v9.9.9" }
        Update-Menu
        if ($script:ui.updateNote.Text -notmatch '9\.9\.9' -or -not $script:ui.updates.Checked) { $failures.Add("the window's update line says '$($script:ui.updateNote.Text)'") }
        $script:settings.checkUpdates = $false
        Update-Menu
        if ($script:ui.updateNote.Text -or $script:ui.updates.Checked) { $failures.Add('the update line shows with Check for updates off') }
        $script:settings.checkUpdates = $true
        $script:update = $null
        Update-Menu
        # A failed check (GitHub's limit, no network yet) is tried again in
        # an hour, not a day: the answer as the request's runspace gives it.
        $fake = [PowerShell]::Create()
        [void]$fake.AddScript({ "failed`nHTTP 403" })
        $script:updateJob = @{ shell = $fake; handle = $fake.BeginInvoke(); started = Get-Date }
        while (-not $script:updateJob.handle.IsCompleted) { Start-Sleep -Milliseconds 50 }
        $script:updateNextAt = (Get-Date).AddDays(1)
        Watch-Updates
        $wait = ($script:updateNextAt - (Get-Date)).TotalMinutes
        if ($script:updateJob -or $script:update -or $wait -lt 55 -or $wait -gt 61) { $failures.Add("after a failed update check the next one is in $([int]$wait) minutes, not an hour") }
        # The real request (its answer is only printed: GitHub limits
        # requests without a token, and a busy CI address can hit it).
        if ($script:version) {
            $script:updateNextAt = Get-Date
            Watch-Updates
            $asked = Get-Date
            while ($script:updateJob -and ((Get-Date) - $asked).TotalSeconds -lt 70) { Start-Sleep -Milliseconds 500; Watch-Updates }
            $script:updateNextAt = (Get-Date).AddDays(1)
            Write-Host "update check against GitHub: $(if ($script:update) { "$($script:update.version) at $($script:update.url)" } else { 'nothing newer' }); launcher.log: $(Get-Content -LiteralPath $launcherLog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'update check' } | Select-Object -Last 1)"
            $script:update = $null
        }
        # The full bench workup's plan, as the dialog makes it and its
        # administrator window reads it back; anything else is refused.
        $plan = Get-WorkupPlan -QuickCheck $true -DiskDrive 'C' -Network $true -Cpu $true -CpuTemps $true -Memory $true
        $planSteps = ConvertFrom-WorkupPlan -Plan $plan
        $planKinds = ($planSteps | ForEach-Object { $_.kind }) -join ','
        if ($planSteps.Count -ne 5 -or $planKinds -ne 'check,disk,network,stress,memory') { $failures.Add("the workup plan '$plan' reads back wrong") }
        $oneStep = ConvertFrom-WorkupPlan -Plan (Get-WorkupPlan -QuickCheck $false -DiskDrive '' -Network $true -Cpu $false -CpuTemps $false -Memory $false)
        if ($oneStep.Count -ne 1 -or $oneStep[0].id -ne 'network') { $failures.Add('a one-step workup plan reads back wrong') }
        foreach ($bad in @('check,check', 'disk:C:1024 -Mode', 'disk:c:1024', 'network:5', 'cpu:300;calc', '')) {
            $refused = $false
            try { ConvertFrom-WorkupPlan -Plan $bad | Out-Null } catch { $refused = $true }
            if (-not $refused) { $failures.Add("the workup plan '$bad' was not refused") }
        }
        Write-Host "workup plan: $plan, about $(Get-WorkupMinutes -Plan $plan) minutes"
        # A workup window that still runs holds its lock file: no second
        # workup beside it.
        New-Item -ItemType Directory -Path $workupRuns -Force | Out-Null
        if (Test-WorkupWindowOpen) { $failures.Add('a workup window was seen running before any started') }
        $heldLock = [System.IO.File]::Open($workupLockFile, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            if (-not (Test-WorkupWindowOpen)) { $failures.Add('a running workup window was not seen') }
        } finally { $heldLock.Dispose() }
        if (Test-WorkupWindowOpen) { $failures.Add('a workup window that ended was still seen running') }
        Remove-Item -LiteralPath $workupLockFile -Force -ErrorAction SilentlyContinue
        if (-not $script:ui.workup.Enabled -or $script:ui.workup.Text -ne 'Full bench workup') { $failures.Add("the workup button says '$($script:ui.workup.Text)'") }
        # ---- The Test center: the bench folder, what a request may ask,
        # what a progress file may pass on, and the status file's shape.
        if (-not $script:benchReady) { $failures.Add('the Test center''s bench folder was not made or not trusted') }
        foreach ($folder in @($benchDir, $benchRequests, $benchJobs)) {
            if (-not (Test-Path -LiteralPath $folder -PathType Container)) { $failures.Add("the bench folder $folder is missing") }
            elseif (Test-FolderOpenToOthers -Folder $folder) { $failures.Add("other accounts can change $folder") }
        }
        $now = [datetime]::UtcNow
        $at = Format-BenchTime $now
        $requestCases = @(
            # ok, ignored, the request (@ID@ and @AT@ filled in)
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"check","options":{},"requested_at":"@AT@"}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"check"}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"drive":"C","size_mb":4096},"requested_at":"@AT@"}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"network","options":{"seconds":1800}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"cpu","options":{"seconds":60,"temps":true}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"power","options":{"seconds":1800,"temps":false}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"memory","options":{"duration":"Standard"}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":["check","memory"],"temps":true}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"start","kind":"monitor","options":{"temps":true}}'),
            @($true, $false, '{"v":1,"id":"@ID@","action":"stop"}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"check","options":{"x":1}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"check","user":"x"}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"stop","kind":"check"}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"size_mb":"1024"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"size_mb":2048}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"drive":"CD"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"drive":"C:"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"disk","options":{"drive":3}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"network","options":{"seconds":61}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"network","options":{"seconds":120.5}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"cpu","options":{"temps":"yes"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"cpu","options":{"seconds":3600}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"memory","options":{"duration":"quick"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":["memory","check"]}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":["check","check"]}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":[]}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":["gpu"]}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"workup","options":{"steps":"check"}}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"Check"}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"gpu"}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"check","options":[]}'),
            @($false, $false, '{"v":1,"id":"@ID@","action":"start","kind":"monitor","options":{"seconds":60}}'),
            @($false, $true, '{"v":2,"id":"@ID@","action":"start","kind":"check"}'),
            @($false, $true, '{"v":"1","id":"@ID@","action":"start","kind":"check"}'),
            @($false, $true, '{"v":1,"id":"abc","action":"start","kind":"check"}'),
            @($false, $true, '{"v":1,"id":"@UP@","action":"start","kind":"check"}'),
            @($false, $true, '{"v":1,"id":"@ID@","action":"go","kind":"check"}'),
            @($false, $true, '{"v":1,"id":"@ID@","action":["start"],"kind":"check"}'),
            @($false, $true, '{"v":1,"id":"@ID@","action":"start","kind":"check","requested_at":"@OLD@"}'),
            @($false, $true, '{"v":1,"id":"@ID@","action":"start","kind":"check","requested_at":"@LATER@"}'),
            @($false, $true, '{"v":1,"id":"@ID@","action":"start","kind":"check","requested_at":"soon"}'),
            @($false, $true, '[{"v":1}]'),
            @($false, $true, 'not json'),
            @($false, $true, ''),
            @($false, $true, ('{"v":1,"pad":"' + ('x' * 5000) + '"}'))
        )
        foreach ($case in $requestCases) {
            $id = [guid]::NewGuid().ToString()
            $text = $case[2].Replace('@ID@', $id).Replace('@UP@', $id.ToUpperInvariant()).Replace('@AT@', $at)
            $text = $text.Replace('@OLD@', (Format-BenchTime $now.AddMinutes(-10))).Replace('@LATER@', (Format-BenchTime $now.AddMinutes(10)))
            $got = ConvertFrom-BenchRequest -Text $text -Now $now
            if ($got.ok -ne $case[0] -or $got.ignore -ne $case[1]) {
                $shown = $text
                if ($shown.Length -gt 140) { $shown = $shown.Substring(0, 140) + '...' }
                $failures.Add("the request $shown gave ok $($got.ok), ignored $($got.ignore) ($($got.error)), not ok $($case[0]), ignored $($case[1])")
            }
        }
        $got = ConvertFrom-BenchRequest -Text ('{"v":1,"id":"' + [guid]::NewGuid().ToString() + '","action":"start","kind":"disk","options":{"drive":"d"}}') -Now $now
        if ($got.options.drive -cne 'D' -or $got.options.size_mb -ne 1024) { $failures.Add("a disk request's options read as drive '$($got.options.drive)', $($got.options.size_mb) MB") }
        $got = ConvertFrom-BenchRequest -Text ('{"v":1,"id":"' + [guid]::NewGuid().ToString() + '","action":"start","kind":"workup"}') -Now $now
        if (($got.options.steps -join ',') -ne 'check,disk,network,cpu,memory' -or $got.options.temps -ne $false) { $failures.Add("a workup request without options reads as steps '$($got.options.steps -join ',')', temps $($got.options.temps)") }
        $got = ConvertFrom-BenchRequest -Text ('{"v":1,"id":"' + [guid]::NewGuid().ToString() + '","action":"start","kind":"cpu","options":{"temps":true}}') -Now $now
        if ($got.options.seconds -ne 300 -or $got.options.temps -ne $true) { $failures.Add('a CPU load test request does not default to 5 minutes') }
        # A progress file: only the known fields go on, each checked.
        $sample = '{"v":1,"kind":"cpu","phase":"Load\u0007 test","percent":42.5,"elapsed_s":61,"remaining_s":null,"live":{"threads":16,"units_per_s":123.4,"errors":0,"cpu_temp_c":71,"cpu_power_w":88.2,"cpu_clock_mhz":4650,"load":"vector","user":"someone"},"done":true,"outcome":"ok","message":"Done","zip":"C:\\Users\\someone\\PCDoctor-stress-20261219-160140.zip","computer":"PC1"}'
        $progress = ConvertTo-BenchProgress (ConvertFrom-Json -InputObject $sample)
        if (-not $progress -or $progress.phase -cne 'Load test' -or $progress.percent -ne 42.5 -or $progress.elapsed_s -ne 61 -or $null -ne $progress.remaining_s) { $failures.Add("a progress file read as '$(ConvertTo-Json -InputObject $progress -Depth 6 -Compress)'") }
        elseif ($progress.Contains('computer') -or $progress.live.Contains('user') -or $null -ne $progress.zip -or $progress.outcome -cne 'ok' -or $progress.live.threads -ne 16 -or $progress.live.load -cne 'vector') { $failures.Add("a progress file passed on '$(ConvertTo-Json -InputObject $progress -Depth 6 -Compress)'") }
        $sample = '{"v":1,"kind":"network","phase":"Pinging","percent":150,"elapsed_s":5,"live":{"targets":[{"name":"router","last_ms":3,"loss_pct":0,"median_ms":2.5},{"name":"192.168.1.1","last_ms":3}],"wifi_signal_pct":80},"done":false}'
        $progress = ConvertTo-BenchProgress (ConvertFrom-Json -InputObject $sample)
        if (-not $progress -or $null -ne $progress.percent -or @($progress.live.targets).Count -ne 1 -or $progress.live.targets[0].name -cne 'router' -or $progress.live.wifi_signal_pct -ne 80 -or $progress.Contains('zip')) { $failures.Add("a network progress file read as '$(ConvertTo-Json -InputObject $progress -Depth 6 -Compress)'") }
        $shown = ConvertTo-Json -InputObject $progress -Depth 6 -Compress
        if ($shown -notmatch '"targets":\[\{"name":"router"') { $failures.Add("a network progress file is written as '$shown'") }
        foreach ($bad in @('{"v":1,"kind":"gpu"}', '[1]', '{"kind":5}')) {
            if (ConvertTo-BenchProgress (ConvertFrom-Json -InputObject $bad)) { $failures.Add("the progress file '$bad' was taken") }
        }
        # The status file, with nothing run yet.
        Write-BenchStatus -Force
        try {
            $status = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($benchStatusFile))
            $fields = ($status.PSObject.Properties | ForEach-Object { $_.Name }) -join ','
            if ($fields -ne 'v,updated_at,app_version,busy,job,history' -or $status.v -ne 1 -or $status.busy -ne $false -or $null -ne $status.job -or @($status.history).Count -ne 0) { $failures.Add("the idle status reads '$([System.IO.File]::ReadAllText($benchStatusFile))'") }
            if ([string]$status.updated_at -cnotmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z') { $failures.Add("the status's time is '$($status.updated_at)'") }
        } catch { $failures.Add("the status file is not JSON: $($_.Exception.Message)") }
        if (Test-Path -LiteralPath "$benchStatusFile.tmp") { $failures.Add('the status file''s temporary file was left') }

        # ---- Tests from the Test center, end to end: a request file as the
        # server writes it, the test run hidden (no elevation prompt in CI),
        # its zip uploaded and its run in the status. Any step that goes
        # wrong prints what the Test center saw (Write-CheckDiagnosis).
        $env:PCDOCTOR_NO_ELEVATE = '1'
        function Send-CheckRequest([string]$Id, [string]$Body) {
            $text = '{"v":1,"id":"' + $Id + '",' + $Body + '}'
            [System.IO.File]::WriteAllText((Join-Path $benchRequests ".$Id.tmp"), $text)
            Move-Item -LiteralPath (Join-Path $benchRequests ".$Id.tmp") -Destination (Join-Path $benchRequests "$Id.json")
        }
        function Write-CheckTail([string]$Path, [int]$Lines, [string]$Name) {
            if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
                Write-Host "-- $Name (last $Lines lines): $Path"
                Get-Content -LiteralPath $Path -Tail $Lines -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "   $_" }
            } else { Write-Host "-- ${Name}: none" }
        }
        function Write-CheckDiagnosis([string]$Id, [string]$What) {
            # Everything the next CI log needs to say what happened.
            Write-Host "======== $What (job $Id): what the Test center saw ========"
            try {
                Write-Host '-- status.json:'
                if (Test-Path -LiteralPath $benchStatusFile) { Write-Host ([System.IO.File]::ReadAllText($benchStatusFile)) } else { Write-Host '   (none)' }
                foreach ($pair in @(@('running job', $script:runningBenchJob), @('last job', $script:benchLast))) {
                    $j = $pair[1]
                    if (-not $j) { Write-Host "-- $($pair[0]): none"; continue }
                    $processId = ''
                    $exited = ''
                    if ($j.process) { try { $processId = $j.process.Id; $exited = $j.process.HasExited } catch { $exited = "unknown ($($_.Exception.Message))" } }
                    Write-Host "-- $($pair[0]): id $($j.id) kind $($j.kind) mode $($j.mode) label '$($j.label)' state $($j.state) started $($j.started) stopping $($j.stopping)"
                    Write-Host "   launch pending: $([bool]$j.launch); process $processId exited $exited exit code $($j.exitCode) at $($j.exitedAt); result '$($j.result)' run '$($j.runId)' error '$($j.error)'"
                    if ($j.command) { Write-Host "   command: $($j.command.arguments)" }
                }
                $run = $script:checkRun
                if ($run) {
                    $upload = 'no'
                    if ($run.upload) { $upload = "$($run.upload.task.Status)" }
                    Write-Host "-- checkRun: kind $($run.kind) started $($run.started) limit $($run.limit) zip '$($run.zip)' size $($run.size) upload $upload seen $($run.seen) lastSign $($run.lastSign)"
                } else { Write-Host '-- checkRun: none' }
                Write-Host "-- monitorRun: $([bool]$script:monitorRun); workup: $([bool]$script:workupRun)"
                $folder = Join-Path $benchJobs $Id
                Write-Host "-- job folder: $folder"
                foreach ($file in @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue)) {
                    Write-Host "   $($file.Name)  $($file.Length) bytes  $($file.LastWriteTime.ToString('HH:mm:ss'))"
                    if ($file.Name -like 'progress*.json') { Write-Host "   $([System.IO.File]::ReadAllText($file.FullName))" }
                }
                Write-Host "-- requests folder: $(@(Get-ChildItem -LiteralPath $benchRequests -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', ')"
                Write-CheckTail $launcherLog 40 'launcher.log'
                Write-Host "-- runs folder: $collectorRuns"
                $items = @(Get-ChildItem -LiteralPath $collectorRuns -Force -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 15)
                foreach ($item in $items) { Write-Host "   $($item.Name)  $(if ($item.PSIsContainer) { 'folder' } else { "$($item.Length) bytes" })  $($item.LastWriteTime.ToString('HH:mm:ss'))" }
                $newest = $items | Where-Object { $_.PSIsContainer -and $_.Name -like 'PCDoctor-*' } | Select-Object -First 1
                $zip = $items | Where-Object { -not $_.PSIsContainer -and $_.Name -like 'PCDoctor-*.zip' } | Select-Object -First 1
                if ($newest -and (Test-Path -LiteralPath (Join-Path $newest.FullName 'collector.log'))) {
                    Write-CheckTail (Join-Path $newest.FullName 'collector.log') 40 'collector.log of the newest run folder'
                } elseif ($zip) {
                    try {
                        Add-Type -AssemblyName System.IO.Compression.FileSystem
                        $archive = [System.IO.Compression.ZipFile]::OpenRead($zip.FullName)
                        try {
                            $entry = $archive.Entries | Where-Object { $_.Name -eq 'collector.log' } | Select-Object -First 1
                            if ($entry) {
                                $reader = New-Object System.IO.StreamReader($entry.Open())
                                try { $lines = $reader.ReadToEnd() -split "`r?`n" } finally { $reader.Dispose() }
                                Write-Host "-- collector.log in $($zip.Name) (last 40 lines):"
                                $lines | Select-Object -Last 40 | ForEach-Object { Write-Host "   $_" }
                            } else { Write-Host "-- $($zip.Name) has no collector.log" }
                        } finally { $archive.Dispose() }
                    } catch { Write-Host "-- could not read $($zip.Name): $($_.Exception.Message)" }
                } else { Write-Host '-- no run folder or zip to read collector.log from' }
                foreach ($name in @('memory-test-progress.txt', 'disk-test-progress.txt', 'network-test-progress.txt')) {
                    $path = Join-Path $collectorRuns $name
                    if (Test-Path -LiteralPath $path) { Write-Host "-- ${name}: $(Get-Content -LiteralPath $path -TotalCount 1)" }
                }
                Write-CheckTail $logFile 20 'server.log'
                Write-Host '-- PowerShell processes:'
                Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | ForEach-Object { Write-Host "   $($_.ProcessId) (parent $($_.ParentProcessId)): $($_.CommandLine)" }
            } catch { Write-Host "(the diagnosis itself failed: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage))" }
            Write-Host '======== end of diagnosis ========'
        }
        function Invoke-CheckTick {
            Watch-Requests; Watch-Monitor; Watch-Check; Watch-Workup; Watch-BenchJob; Write-BenchStatus
        }
        function Wait-CheckJob([string]$Id, [int]$Minutes, [int]$StopAfter = 0) {
            # Ticks as the window's timer does until the job with this id has
            # ended (and its upload is done). $StopAfter: seconds after its
            # process starts to ask it to stop. A line every 30 seconds says
            # how it goes.
            $began = Get-Date
            $until = $began.AddMinutes($Minutes)
            $seen = @{ ended = $false; progress = $false; visible = $false; refused = ''; asked = $false; stopSent = $false }
            $running = $null
            $traced = $began
            while ((Get-Date) -lt $until) {
                Invoke-CheckTick
                $job = $script:runningBenchJob
                $mine = $job -and $job.id -eq $Id
                if ($mine) {
                    if ($job.progress) { $seen.progress = $true }
                    if ($job.process) {
                        if (-not $running) { $running = Get-Date }
                        try { $job.process.Refresh(); if (Test-CheckWindowVisible $job.process) { $seen.visible = $true } } catch { }
                        if (-not $seen.asked) {
                            # One test at a time, from the window or the Test center.
                            $seen.asked = $true
                            $seen.refused = [string](Start-BenchJob -Mode 'network' -Options @{ seconds = 120 } -Origin 'app')
                        }
                        if ($StopAfter -and -not $seen.stopSent -and ((Get-Date) - $running).TotalSeconds -ge $StopAfter) {
                            $seen.stopSent = $true
                            Send-CheckRequest -Id ([guid]::NewGuid().ToString()) -Body '"action":"stop"'
                        }
                    }
                }
                if (((Get-Date) - $traced).TotalSeconds -ge 30) {
                    $traced = Get-Date
                    $line = "   ... $([int]((Get-Date) - $began).TotalSeconds) s:"
                    if ($mine) {
                        $line += " $($job.state)"
                        if ($job.progress) { $line += ", '$($job.progress.phase)' $($job.progress.percent)%" }
                        if ($job.exitedAt) { $line += ", process ended (exit code $($job.exitCode))" }
                    } elseif ($job) { $line += " another job runs: '$($job.label)' ($($job.id))" }
                    else { $line += ' no job running' }
                    if ($script:checkRun) { $line += "; result zip '$([System.IO.Path]::GetFileName([string]$script:checkRun.zip))', sending: $(if ($script:checkRun.upload) { $script:checkRun.upload.task.Status } else { 'no' })" }
                    Write-Host $line
                }
                if (-not $mine -and -not $script:checkRun -and -not $script:monitorRun -and $script:benchLast -and $script:benchLast.id -eq $Id) { $seen.ended = $true; break }
                Start-Sleep -Seconds 1
            }
            return $seen
        }
        function Reset-CheckBench([string]$Id) {
            # A job that did not end in time: stopped, its process ended, so
            # the next check starts clean (and says so).
            if (-not $script:runningBenchJob -and -not $script:checkRun -and -not $script:monitorRun -and -not $script:workupRun) { return }
            Write-Host "   (job $Id did not end in time: stopping it)"
            Stop-BenchJob
            $job = $script:runningBenchJob
            if ($job -and $job.process) { try { Invoke-TaskKill -ProcessId $job.process.Id } catch { } }
            Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($collectorDir) } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
            $until = (Get-Date).AddSeconds(45)
            while (($script:runningBenchJob -or $script:checkRun -or $script:monitorRun -or $script:workupRun) -and (Get-Date) -lt $until) { Invoke-CheckTick; Start-Sleep -Seconds 1 }
            if ($script:runningBenchJob -or $script:checkRun -or $script:monitorRun -or $script:workupRun) {
                $failures.Add("the Test center stayed busy after its job $Id was stopped and its process ended")
                Write-CheckDiagnosis -Id $Id -What 'still busy after the stop'
                $script:runningBenchJob = $null; $script:checkRun = $null; $script:monitorRun = $null; $script:workupRun = $null
            }
        }
        function Test-CheckJob([string]$Id, [string]$What, $Seen, [string[]]$States, [bool]$NeedRun) {
            # The job ended as it should; otherwise a failure and the diagnosis.
            $last = $script:benchLast
            $problems = New-Object System.Collections.Generic.List[string]
            if (-not $Seen.ended) { $problems.Add('it did not end in time') }
            if (-not $last -or $last.id -ne $Id) { $problems.Add("the last job is '$(if ($last) { $last.id })'") }
            elseif ($States -notcontains $last.state) { $problems.Add("it ended '$($last.state)' ($($last.error))") }
            elseif ($NeedRun -and -not (Test-RunId $last.runId)) { $problems.Add("it has no run ('$($last.runId)')") }
            if ($Seen.visible) { $problems.Add('it showed a window') }
            if ($problems.Count) {
                $failures.Add("${What}: $($problems -join '; ')")
                Write-CheckDiagnosis -Id $Id -What $What
            }
            Reset-CheckBench -Id $Id
            return ($problems.Count -eq 0)
        }
        function Get-CheckStatus {
            try { return ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($benchStatusFile)) } catch { return $null }
        }
        function Get-CheckCount($Value) {
            # How many items a JSON array has; 0 for null (@($null) counts 1).
            if ($null -eq $Value) { return 0 }
            return @($Value).Count
        }
        $collectorProgress = Test-ScriptTakesProgress -Path (Join-Path $collectorDir 'Collect-PCDoctor.ps1')
        Write-Host "collector takes -ProgressJson/-StopFile: $collectorProgress"

        # The hidden start in a runspace, as for a test that runs as
        # administrator (CI cannot answer the Windows question): it starts,
        # shows no window and its exit code comes back.
        $launch = Start-HiddenProcess -Arguments '-NoProfile -NonInteractive -Command "Start-Sleep -Seconds 2; exit 7"' -Elevated $false -InRunspace
        $until = (Get-Date).AddSeconds(30)
        while (-not (Test-HiddenProcessReady $launch) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 200 }
        if (-not (Test-HiddenProcessReady $launch)) { $failures.Add('the hidden start in a runspace did not answer in 30 seconds') }
        else {
            $answer = Receive-HiddenProcess $launch
            if (-not $answer.process) { $failures.Add("the hidden start in a runspace failed: $($answer.error)") }
            else {
                $answer.process.Refresh()
                if (Test-CheckWindowVisible $answer.process) { $failures.Add('the hidden start in a runspace showed a window') }
                if (-not $answer.process.WaitForExit(30000)) { $failures.Add('the hidden test process did not end') }
                elseif ($answer.process.ExitCode -ne 7) { $failures.Add("the hidden test process's exit code read $($answer.process.ExitCode), not 7") }
                else { Write-Host 'hidden start in a runspace: started, no window, exit code 7' }
            }
        }

        # "Check this PC".
        Write-LauncherLog 'check: Check this PC from the Test center'
        Write-Host 'check this PC: a request from the Test center'
        $checkId = [guid]::NewGuid().ToString()
        Send-CheckRequest -Id $checkId -Body ('"action":"start","kind":"check","options":{},"requested_at":"' + (Format-BenchTime (Get-Date)) + '"')
        Invoke-CheckTick
        if (-not $script:runningBenchJob -or $script:runningBenchJob.id -ne $checkId -or -not $script:runningBenchJob.label -or -not $script:runningBenchJob.started) {
            $failures.Add("the check's job reads id '$($script:runningBenchJob.id)', label '$($script:runningBenchJob.label)', started '$($script:runningBenchJob.started)'")
        }
        $seen = Wait-CheckJob -Id $checkId -Minutes 6
        $status = Get-CheckStatus
        $checkRunId = $(if ($script:benchLast) { $script:benchLast.runId } else { '' })
        if (Test-CheckJob -Id $checkId -What 'the Test center''s Check this PC' -Seen $seen -States @('done') -NeedRun $true) {
            if ($seen.refused -notmatch 'is running') { $failures.Add("a second test started beside the check: '$($seen.refused)'") }
            if ($collectorProgress -and -not $seen.progress) { $failures.Add('the check''s live progress never showed'); Write-CheckDiagnosis -Id $checkId -What 'no live progress' }
            if (-not $status -or $status.job.id -ne $checkId -or $status.job.state -ne 'done' -or $status.job.run_url -cne "/runs/$checkRunId" -or $status.job.kind -ne 'check' -or $status.job.label -ne 'Check this PC') {
                $failures.Add("the status after the check reads '$([System.IO.File]::ReadAllText($benchStatusFile))'")
            } elseif ((Get-CheckCount $status.history) -lt 1 -or $status.history[0].id -ne $checkId -or $status.history[0].run_url -cne "/runs/$checkRunId") {
                $failures.Add('the check is not first in the status history')
            }
        }
        if (-not $script:lastCheck -or $script:lastCheck -like 'The *') { $failures.Add("Check this PC did not give a diagnosis: '$script:lastCheck'") }
        if (Test-Path -LiteralPath (Join-Path $benchRequests "$checkId.json")) { $failures.Add('the request file was not deleted') }
        Write-Host "check this PC: $script:lastCheck"
        Write-LauncherLog "check: Check this PC done: $script:lastCheck"

        # A full bench workup with one step: the hidden workup process, its
        # step's own progress file, the step's run.
        Write-Host 'full bench workup (Check this PC only): a request from the Test center'
        $workupId = [guid]::NewGuid().ToString()
        Send-CheckRequest -Id $workupId -Body '"action":"start","kind":"workup","options":{"steps":["check"]}'
        # Its steps show, waiting, from the moment it starts (while Windows asks).
        Watch-Requests
        $first = $script:runningBenchJob
        if (-not $first -or $first.id -ne $workupId -or (Get-CheckCount $first.steps) -ne 1 -or $first.steps[0].state -ne 'pending' -or $first.steps[0].id -ne 'check') {
            $failures.Add("the workup's steps at its start read '$(if ($first) { ConvertTo-Json -InputObject $first.steps -Depth 3 -Compress })'")
        }
        $seen = Wait-CheckJob -Id $workupId -Minutes 6
        $status = Get-CheckStatus
        if (Test-CheckJob -Id $workupId -What 'the Test center''s workup' -Seen $seen -States @('done') -NeedRun $false) {
            $steps = $script:benchLast.steps
            $step = $(if ((Get-CheckCount $steps) -ge 1) { $steps[0] } else { $null })
            if (-not $step -or @('passed', 'failed') -notcontains $step.state -or -not (Test-RunId $step.run_id)) {
                $failures.Add("the workup's step reads '$(ConvertTo-Json -InputObject $step -Depth 3 -Compress)'")
                Write-CheckDiagnosis -Id $workupId -What 'the workup step'
            }
            if ($collectorProgress -and -not $seen.progress) { $failures.Add('the workup step''s live progress never showed') }
            $statusSteps = $(if ($status -and $status.job) { $status.job.steps } else { $null })
            if ((Get-CheckCount $statusSteps) -ne 1 -or $statusSteps[0].id -ne 'check' -or $status.job.id -ne $workupId) { $failures.Add("the status after the workup reads '$([System.IO.File]::ReadAllText($benchStatusFile))'") }
            Write-Host "full bench workup: $($script:benchLast.state), step $($step.state)"
        }

        # "Diagnose this PC" (the main button, and Setup's -Diagnose): its
        # steps, where its end opens, and its start as the window starts it,
        # stopped at once (the whole diagnosis takes about 15 minutes).
        $diagnoseAll = Get-DiagnoseSteps -DiskReady $true
        if (($diagnoseAll -join ',') -ne 'check,disk,network,cpu,memory') { $failures.Add("the diagnosis's steps read '$($diagnoseAll -join ',')'") }
        if (((Get-DiagnoseSteps -DiskReady $false) -join ',') -ne 'check,network,cpu,memory') { $failures.Add('without room on the Windows drive the diagnosis still runs the disk test') }
        # A workup step's upload carries the workup's id, only as a GUID.
        $sessionId = [guid]::NewGuid().ToString()
        if ((Get-UploadSession $sessionId) -cne $sessionId) { $failures.Add("the upload session '$sessionId' was dropped") }
        # The last one in its own parentheses: a comma binds tighter than +.
        foreach ($bad in @('', $sessionId.ToUpperInvariant(), 'abc', "$sessionId x", (('a' * 36) + "`n"))) {
            if (Get-UploadSession $bad) { $failures.Add("the upload session '$bad' was taken") }
        }
        $linkKey = 'AbCdEfGhIjKlMnOpQrStUvWxYz_-0123456789abcd'
        foreach ($case in @(
                @('abc123', '', '/runs/abc123/health'),
                @('abc123', $linkKey, "/r/$linkKey/health?sent=1"),
                @('abc123', 'short', '/runs/abc123/health'),
                @('../x', '', '/'),
                @('', 'not a link key at all, it has spaces', '/'))) {
            $got = Get-HealthPath -RunId $case[0] -ShareKey $case[1]
            if ($got -cne $case[2]) { $failures.Add("the health summary of run '$($case[0])' with link '$($case[1])' opens '$got', not '$($case[2])'") }
        }
        $resultSteps = @(
            @{ id = 'check'; runId = 'checkrun'; shareKey = '' },
            @{ id = 'disk'; runId = 'diskrun'; shareKey = '' },
            @{ id = 'memory'; runId = ''; shareKey = '' })
        if ((Get-WorkupResultPath -Steps $resultSteps) -cne '/runs/checkrun/health') { $failures.Add("a finished workup opens '$(Get-WorkupResultPath -Steps $resultSteps)', not its check's health summary") }
        $resultSteps[0].runId = ''
        if ((Get-WorkupResultPath -Steps $resultSteps) -cne '/runs/diskrun/health') { $failures.Add("a finished workup without a check result opens '$(Get-WorkupResultPath -Steps $resultSteps)', not its last result's health summary") }
        $resultSteps[1].runId = ''
        if ((Get-WorkupResultPath -Steps $resultSteps) -cne '/') { $failures.Add('a finished workup without any result does not open the Runs page') }
        Write-Host 'diagnose this PC: started as the window does, stopped at once'
        $script:checkOpened.Clear()
        $problem = Start-Diagnosis -Auto
        $diagnosis = $script:runningBenchJob
        if ($problem -or -not $diagnosis) { $failures.Add("Diagnose this PC did not start: '$problem'") }
        else {
            $wantSteps = (Get-DiagnoseSteps -DiskReady (Test-SystemDriveTestable)) -join ','
            $gotSteps = ($diagnosis.steps | ForEach-Object { $_.id }) -join ','
            if ($diagnosis.kind -ne 'workup' -or $diagnosis.origin -ne 'window' -or $diagnosis.label -ne 'PC diagnosis' -or -not (Test-DiagnoseJob $diagnosis) -or $gotSteps -ne $wantSteps -or -not ([string]$diagnosis.plan).Contains('cpu:300:temps')) {
                $failures.Add("the diagnosis's job reads kind '$($diagnosis.kind)', origin '$($diagnosis.origin)', label '$($diagnosis.label)', steps '$gotSteps' (not '$wantSteps'), plan '$($diagnosis.plan)'")
            }
            if (-not $script:checkOpened.Contains('/bench?diagnosing=1')) { $failures.Add("Diagnose this PC opened '$($script:checkOpened -join ', ')', not the Test center") }
            if ($script:ui.diagnose.Text -ne 'Show the diagnosis' -or -not $script:ui.diagnose.Enabled -or $script:ui.workup.Text -ne 'Stop the diagnosis') { $failures.Add("while the diagnosis runs the buttons say '$($script:ui.diagnose.Text)' and '$($script:ui.workup.Text)'") }
            # Asked again while it runs: it shows the running one.
            $script:checkOpened.Clear()
            $again = Start-Diagnosis -Auto
            if ($again -or -not [object]::ReferenceEquals($script:runningBenchJob, $diagnosis) -or -not $script:checkOpened.Contains('/bench')) { $failures.Add("a second Diagnose this PC did not just show the running one: '$again'") }
            # No account exists in this check: the window says the browser
            # shows the diagnosis once the account is made.
            $note = [string](Get-BenchNote)
            if ($note -notmatch 'once you have made your account') { $failures.Add("the window's line during the diagnosis reads '$note'") }
            Stop-BenchJob
            $script:checkOpened.Clear()
            $seen = Wait-CheckJob -Id $diagnosis.id -Minutes 4
            if (Test-CheckJob -Id $diagnosis.id -What 'Diagnose this PC, stopped' -Seen $seen -States @('stopped', 'done') -NeedRun $false) {
                $opened = $script:checkOpened -join ', '
                if ($script:checkOpened.Count -lt 1 -or $script:checkOpened[$script:checkOpened.Count - 1] -cnotmatch '^(/|/runs/[A-Za-z0-9_-]+/health|/r/[A-Za-z0-9_-]+/health\?sent=1)\z') { $failures.Add("the stopped diagnosis opened '$opened' at its end, not a health summary or the Runs page") }
                if ($script:ui.diagnose.Text -ne 'Diagnose this PC' -or $script:ui.workup.Text -ne 'Full bench workup') { $failures.Add("after the diagnosis the buttons say '$($script:ui.diagnose.Text)' and '$($script:ui.workup.Text)'") }
                Write-Host "diagnose this PC: $(if ($script:benchLast) { $script:benchLast.state }); opened at its end: $opened"
            }
        }

        # "CPU load test": the monitor with a live session, a 1-minute test
        # saved, picked up, uploaded and diagnosed.
        Write-Host 'CPU load test: a request from the Test center'
        $script:lastCheck = $null
        $cpuId = [guid]::NewGuid().ToString()
        Send-CheckRequest -Id $cpuId -Body '"action":"start","kind":"cpu","options":{"seconds":60,"temps":false}'
        $seen = Wait-CheckJob -Id $cpuId -Minutes 6
        $null = Test-CheckJob -Id $cpuId -What 'the Test center''s CPU load test' -Seen $seen -States @('done') -NeedRun $true
        if (-not $script:lastCheck -or $script:lastCheck -like 'The *') { $failures.Add("the CPU load test did not give a diagnosis: '$script:lastCheck'") }
        Write-Host "CPU load test: $script:lastCheck"

        # Stop, from the Test center: the network test ends early and its
        # result so far is still sent; the monitor ends.
        if ($script:openFolder) {
            # The network test never asks for administrator rights, so the
            # folder guard always applies to it: from a folder other accounts
            # can change (the unzipped bundle on the CI runner) it is refused,
            # which is right. The installed copy's check runs it.
            Write-Host 'network test, stopped after 20 seconds: refused here, the folder is open to other accounts (right); the installed copy tests it'
        } elseif (Test-ScriptTakesProgress -Path (Join-Path $collectorDir 'Test-PCDoctorNetwork.ps1')) {
            Write-Host 'network test, stopped after 20 seconds'
            $netId = [guid]::NewGuid().ToString()
            Send-CheckRequest -Id $netId -Body '"action":"start","kind":"network","options":{"seconds":600}'
            $seen = Wait-CheckJob -Id $netId -Minutes 5 -StopAfter 20
            $stopFile = $(if ($script:benchLast) { $script:benchLast.stopFile } else { '' })
            if (Test-CheckJob -Id $netId -What 'the stopped network test' -Seen $seen -States @('stopped') -NeedRun $true) {
                if ($stopFile -and (Test-Path -LiteralPath $stopFile)) { $failures.Add('the stop file was left after the test ended') }
            }
            Write-Host "network test: $(if ($script:benchLast) { $script:benchLast.state })"
        } else { Write-Host 'network test stop: the collector takes no -StopFile here' }
        if (Test-ScriptTakesProgress -Path (Join-Path $collectorDir 'Watch-PCDoctor.ps1')) {
            Write-Host 'monitor, stopped after 20 seconds'
            $monitorId = [guid]::NewGuid().ToString()
            Send-CheckRequest -Id $monitorId -Body '"action":"start","kind":"monitor","options":{"temps":false}'
            $seen = Wait-CheckJob -Id $monitorId -Minutes 3 -StopAfter 20
            $null = Test-CheckJob -Id $monitorId -What 'the stopped monitor' -Seen $seen -States @('stopped') -NeedRun $false
            Write-Host "monitor: $(if ($script:benchLast) { $script:benchLast.state })"
        } else { Write-Host 'monitor stop: the monitor takes no -StopFile here' }
        # A refused request is a failed job with the reason.
        $badId = [guid]::NewGuid().ToString()
        Send-CheckRequest -Id $badId -Body '"action":"start","kind":"disk","options":{"size_mb":2048}'
        Watch-Requests
        if (-not $script:benchLast -or $script:benchLast.id -ne $badId -or $script:benchLast.state -ne 'failed' -or $script:benchLast.error -notmatch 'size_mb') { $failures.Add("a refused request shows as '$(if ($script:benchLast) { $script:benchLast.state })': '$(if ($script:benchLast) { $script:benchLast.error })'") }
        $status = Get-CheckStatus
        if (-not $status -or (Get-CheckCount $status.history) -lt 1 -or (Get-CheckCount $status.history) -gt 10 -or $status.history[0].id -ne $badId) { $failures.Add('the refused request is not first in the history') }
        if ($status) { Write-Host "status after the Test center's runs: $(([System.IO.File]::ReadAllText($benchStatusFile)).Length) bytes, $(Get-CheckCount $status.history) in the history" }
        $linkRoot = Join-Path $homeDir 'shortcut-check'
        New-Item -ItemType Directory -Path $linkRoot -Force | Out-Null
        Update-Shortcuts $linkRoot
        if ($script:installed) {
            # Setup made the Start menu and desktop shortcuts: no second pair.
            if (Test-Path -LiteralPath (Join-Path $linkRoot 'Desktop.lnk')) { $failures.Add('the installed copy made its own desktop shortcut beside Setup''s') }
            Set-Shortcut (Join-Path $linkRoot 'Desktop.lnk') "`"$startPyw`""
        } else {
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $linkRoot 'Desktop.lnk'))
            if ($link.TargetPath -ne $pythonw -or -not $link.Arguments.StartsWith('-I ') -or -not $link.Arguments.Contains('start.pyw')) { $failures.Add("the desktop shortcut points at '$($link.TargetPath) $($link.Arguments)'") }
        }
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
    if ($Diagnose) {
        # The running one diagnoses (Watch-Server). It makes the event just
        # after taking the mutex, so give a copy that is starting a moment;
        # one too old to have it shows its window instead.
        $asked = $false
        for ($attempt = 0; $attempt -lt 40 -and -not $asked; $attempt++) {
            $existing = $null
            if ([System.Threading.EventWaitHandle]::TryOpenExisting('Local\PCDoctorDiagnose', [ref]$existing)) {
                [void]$existing.Set()
                $existing.Dispose()
                $asked = $true
            } else { Start-Sleep -Milliseconds 250 }
        }
        if (-not $asked) { [void]$script:showEvent.Set() }
    } elseif (-not $Background) { [void]$script:showEvent.Set() }
    exit 0
}
# Setup and the uninstaller set this to close PC Doctor before they replace
# or remove its files (an update keeps the data folder).
$script:quitEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\PCDoctorQuit')
# A second start with -Diagnose sets this: diagnose here (Watch-Server).
$script:diagnoseEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\PCDoctorDiagnose')
# Setup's "Diagnose this PC now": once the server answers.
if ($Diagnose) { $script:diagnosePending = $true }
# Only now, as the one launcher: it stops tests left from before and drops
# old requests. Before the server starts, which is told where it is.
Initialize-BenchFolder
Write-LauncherLog "launcher started from $bundle (version $(if ($script:version) { $script:version } else { 'unknown' })$(if ($script:installed) { ', installed by Setup' }))"
try {
    New-Tray
    try { Update-Shortcuts '' } catch { Write-LauncherLog "shortcuts: $($_.Exception.Message)" }
    Start-Server
    $script:icon.Visible = $true
    if (-not $Background -or $Diagnose) { Show-Window }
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
