<#
.SYNOPSIS
    PC Doctor collector: reads a PC's hardware health and performance data into one folder.

.DESCRIPTION
    READ-ONLY. This script changes no settings, installs nothing and fixes nothing.
    It reads hardware and performance facts and writes them to a run folder (and a
    .zip of it) that the PC Doctor dashboard can diagnose.

    Two modes:
      Quick    About 20 seconds. PC specs, hardware events from the event log,
               disk health. Enough for crashes, shutdowns and failing drives.
      Capture  Quick, plus frame times and sensor readings while a game or stress
               test runs (5 minutes by default). Needed for stutter, overheating
               and CPU/GPU-limit questions.

    Frame times need PresentMon. The collector download includes it; a copy
    without it fetches and checks it at the first capture (Get-Tools.ps1).
    Temperatures need LibreHardwareMonitor running with Options > Remote Web
    Server > Run switched on. Without them the capture still runs with what
    Windows itself can report.

    What is collected, and what never is: docs/privacy.md

.PARAMETER Mode
    Quick or Capture. Without it, the script asks.

.PARAMETER Seconds
    Length of a capture. Default 300 (5 minutes).

.PARAMETER Label
    A note to recognise this run by, e.g. "bench 3, after repaste".
    Never a customer's name.

.PARAMETER Process
    Capture only this program's frames, e.g. "game.exe". Without it, the
    busiest program on screen is kept.

.PARAMETER OutputDir
    Where run folders go. Default: a "runs" folder next to this script.

.PARAMETER UploadUrl
    Address of a PC Doctor server to send the run to, e.g. http://192.168.1.20:8080

.PARAMETER ResultLinkFile
    Set by PCDoctor.cmd when it asks for administrator rights: the file in
    this user's temp folder to hand the result link back through, so the
    window that is not elevated opens it in the browser. Any other path is
    ignored.

.PARAMETER EventDays
    How far back to read the event log. Default 30 days.

.PARAMETER StartDelay
    Seconds to wait before a capture starts, to switch to the game. Default 10
    when run by hand, 0 with -NonInteractive.

.PARAMETER NoDownload
    Never fetch PresentMon, even when it is missing. Frame times are then
    skipped unless it is already in the tools folder.

.PARAMETER InstallTemperatureDriver
    Install the temporary CPU-temperature driver (PawnIO) without asking, for
    unattended captures. It is removed when the capture ends.

.PARAMETER NoTemperatureDriver
    Never offer the temporary CPU-temperature driver.

.PARAMETER NonInteractive
    Ask nothing and wait for nothing (for scripts and tests).

.PARAMETER AllEvents
    Also put events_all.json in the run: every Critical, Error and Warning
    event from the System, Application and Setup logs in the event window
    (at most 2,000, newest first), each message scrubbed of paths and names.
    Off unless asked for; it is uploaded with the run (docs/privacy.md).

.PARAMETER ExportEventLogs
    Also save the System, Application and Setup event logs as .evtx files
    (for Event Viewer) in a new PCDoctor-eventlogs-... folder next to the
    run. They hold user names and program paths, so they stay on this PC:
    never in the zip, never uploaded. The Security log is not saved.

.PARAMETER WholeEventLogs
    With -ExportEventLogs or -EventLogsOnly: save the whole logs instead of
    the last -EventDays days.

.PARAMETER EventLogsOnly
    Only save the .evtx event logs (as -ExportEventLogs) and make no run.
    The PC Doctor window's "Save event logs" button uses this.

.PARAMETER ProgressJson
    Set by the PC Doctor window: a file to write the check's progress to,
    about once a second (docs/run-format.md, "Progress file").

.PARAMETER StopFile
    Set by the PC Doctor window: once this file exists the check skips its
    remaining steps (a capture ends early) and saves what it has read.

.EXAMPLE
    .\Collect-PCDoctor.ps1
    Asks which mode, then runs it.

.EXAMPLE
    .\Collect-PCDoctor.ps1 -Mode Capture -Seconds 300 -Label "after repaste" -UploadUrl http://localhost:8080
#>
[CmdletBinding()]
param(
    [ValidateSet('Quick', 'Capture')]
    [string]$Mode,
    [ValidateRange(5, 3600)]
    [int]$Seconds = 300,
    [string]$Label = '',
    [string]$Process = '',
    [string]$OutputDir = '',
    [string]$UploadUrl = '',
    [string]$ResultLinkFile = '',
    [ValidateRange(1, 365)]
    [int]$EventDays = 30,
    [int]$StartDelay = -1,
    [string]$PresentMonPath = '',
    [string]$LhmUrl = 'http://localhost:8085',
    [switch]$NoDownload,
    [switch]$InstallTemperatureDriver,
    [switch]$NoTemperatureDriver,
    [switch]$NoZip,
    [switch]$NonInteractive,
    [switch]$AllEvents,
    [switch]$ExportEventLogs,
    [switch]$WholeEventLogs,
    [switch]$EventLogsOnly,
    [string]$ProgressJson = '',
    [string]$StopFile = ''
)

$ErrorActionPreference = 'Continue'
# As administrator, modules load only from Windows' own folder and Program
# Files, never from the user's Documents\WindowsPowerShell\Modules (first in
# PSModulePath on Windows PowerShell 5.1), where any program running as the
# user could put a module named like one the collector uses (CimCmdlets,
# Storage) that would then load as administrator (review 2026-12-15). Set
# before the first command that can load a module, so the check is plain
# .NET; restored with PATH before the script ends.
$userModulePath = $env:PSModulePath
$elevatedAtStart = $false
try {
    $elevatedAtStart = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
if ($elevatedAtStart) {
    $systemModules = [Environment]::SystemDirectory + '\WindowsPowerShell\v1.0\Modules'
    $programFiles = [Environment]::GetFolderPath('ProgramFiles')
    $env:PSModulePath = $systemModules + ';' + $programFiles + '\WindowsPowerShell\Modules'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        # PowerShell 7's own modules (CimCmdlets and the rest) live in its
        # install folder, which only administrators can change.
        $env:PSModulePath = $PSHOME + '\Modules;' + $programFiles + '\PowerShell\Modules;' + $env:PSModulePath
    }
}
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $scriptDir 'PCDoctorCollector.psm1') -Force -DisableNameChecking

$log = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]

# For the PC Doctor window, which runs this with a hidden window.
$progress = New-PCDoctorProgressWriter -Path $ProgressJson -StopFile $StopFile -Kind 'check'
$script:checkStopped = $false
trap {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ('The check stopped on an error: ' + $_.Exception.Message)
    break
}
function Set-CheckProgress {
    param([string]$Step, [string]$Phase, $Percent, $RemainingSeconds = $null, [switch]$Force)
    Write-PCDoctorProgress -Writer $progress -Phase $Phase -Percent $Percent -RemainingSeconds $RemainingSeconds `
        -Live (ConvertTo-PCDoctorCheckProgressLive -Step $Step) -Force:$Force
}
function Test-CheckStop {
    # True once the PC Doctor window asked to stop (-StopFile): the steps
    # not yet run are skipped and what was read is saved.
    if (-not $script:checkStopped -and (Test-PCDoctorStopRequested -Writer $progress)) {
        $script:checkStopped = $true
        Add-Warning 'The check was stopped before the end, as asked: the steps not yet run were skipped.'
    }
    return $script:checkStopped
}

function Write-Step {
    param([string]$Text)
    $log.Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text))
    Write-Host "  $Text"
}

function Add-Warning {
    param([string]$Text)
    $warnings.Add($Text)
    $log.Add(('{0}  WARNING: {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text))
    Write-Host "  ! $Text" -ForegroundColor Yellow
}

$interactive = (-not $NonInteractive) -and [Environment]::UserInteractive
$version = Get-PCDoctorCollectorVersion
$isAdmin = Test-PCDoctorAdmin
# Windows on ARM: the bundled temperature driver and PresentMon are x64 builds.
$onArm = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64')
# As administrator, the programs this starts search only Windows' own and
# Program Files folders for missing DLLs, never the user's PATH folders.
# Restored before the script ends, for a window it was typed in.
$userPath = $env:PATH
if ($isAdmin) {
    $safePath = Get-PCDoctorSafePath
    if ($safePath) { $env:PATH = $safePath }
}

Write-Host ''
Write-Host "PC Doctor collector $version" -ForegroundColor Cyan
Write-Host 'Read-only: this changes nothing on this PC. It reads hardware and performance data only.'
Write-Host '(One exception, only if you allow it: a capture can install a temperature driver and removes it afterwards.)'
Write-Host ''

# The monitor (Watch-PCDoctor.ps1) may be using the temperature driver in
# another window: it holds a lock while it does. Then this capture leaves the
# driver alone (no cleanup of "leftovers", no install or removal) and reads
# without it. When this capture takes the lock, it keeps it until it ends, so
# a monitor started meanwhile does the same.
$driverLock = $null
$driverBusy = $false
if ($isAdmin) {
    try { $driverLock = Enter-PCDoctorDriverLock } catch { $driverLock = $null }
    $driverBusy = [bool]($driverLock -and $driverLock.Busy)
}

# A capture that was cut short (the window closed) can leave behind the
# temperature driver it installed. Remove it now.
if ($isAdmin -and -not $driverBusy -and (Test-PCDoctorPawnIOLeftBehind)) {
    Write-Step 'Removing the temperature driver (PawnIO) an earlier PC Doctor capture installed and could not remove ...'
    # The installer runs only from a secure copy that passed its checks;
    # otherwise PawnIO's own signed uninstaller and pnputil do it.
    $earlierTools = Get-PCDoctorTemperatureTools -CollectorDir $scriptDir
    $earlierCopy = $null
    if ($earlierTools -and -not $earlierTools.Problem) {
        try { $earlierCopy = Copy-PCDoctorTemperatureTools -Tools $earlierTools } catch { $log.Add("Earlier driver cleanup: $($_.Exception.Message)") }
    }
    $left = Uninstall-PCDoctorPawnIO -Installer $(if ($earlierCopy) { $earlierCopy.Installer })
    if ($earlierCopy) { Remove-Item -LiteralPath $earlierCopy.Folder -Recurse -Force -ErrorAction SilentlyContinue }
    if ($left.clean) { Write-Step 'Removed.' }
    else { Add-Warning 'The temperature driver (PawnIO) from an earlier capture could not be removed completely. Remove it in Settings > Apps > Installed apps > PawnIO.' }
}

if (-not $isAdmin) {
    Add-Warning 'Not running as administrator: disk wear and temperature counters and frame times may be unavailable. Start PCDoctor.cmd instead to be asked for administrator rights.'
}

# ---- only the full event logs (-EventLogsOnly) ---------------------------
# Saved next to the runs, kept on this PC; no run, nothing uploaded.
if ($EventLogsOnly) {
    $eventLogRoot = $OutputDir
    if (-not $eventLogRoot) { $eventLogRoot = Join-Path $scriptDir 'runs' }
    $eventLogRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($eventLogRoot)
    $eventLogFolder = Save-PCDoctorEventLogs -OutputDir $eventLogRoot -Days $EventDays -WholeLog:$WholeEventLogs -Open:$interactive
    Complete-PCDoctorProgress -Writer $progress -Outcome $(if ($eventLogFolder) { 'ok' } else { 'error' }) -Message $(if ($eventLogFolder) { 'The event logs are saved on this PC.' } else { 'The event logs could not be saved.' })
    Write-Host ''
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    if ($eventLogFolder) { exit 0 }
    exit 1
}

# ---- what to do ---------------------------------------------------------
if (-not $Mode) {
    if ($interactive) {
        Write-Host '  1) Quick health check   - about 20 seconds: specs, crash and hardware events, disk health'
        Write-Host '  2) Performance capture  - 5 minutes while a game or stress test runs: adds frame times and sensors'
        $choice = Read-PCDoctorAnswer -Prompt '  Choose 1 or 2 [1]'
        if ($choice.Trim() -eq '2') { $Mode = 'Capture' } else { $Mode = 'Quick' }
        # No label question: nearly everyone pressed Enter, and a run can be
        # renamed on the dashboard. -Label still sets one.
        Write-Host ''
    } else {
        $Mode = 'Quick'
    }
}
$Label = Protect-PCDoctorText -Text $Label -MaxLength 200

# Downloaded from a PC Doctor dashboard: it put its address in send-to.txt.
# Asked now, so nobody has to wait at the screen for the end.
if (-not $UploadUrl -and $interactive) {
    $sendTo = Get-PCDoctorSendTo -Folder $scriptDir
    if ($sendTo) {
        $answer = Read-PCDoctorAnswer -Prompt "  Send the result to $sendTo for the diagnosis? It goes only there [Y/n]"
        if (-not $answer.Trim() -or $answer.Trim() -match '^(y|yes|j|ja|o|oui|s|si|sim)$') { $UploadUrl = $sendTo }
        else { Write-Host '  Not sent. The zip stays in the runs folder.' }
        Write-Host ''
    }
}
if ($StartDelay -lt 0) { $StartDelay = $(if ($interactive -and $Mode -eq 'Capture') { 10 } else { 0 }) }

# ---- where it goes ------------------------------------------------------
if (-not $OutputDir) { $OutputDir = Join-Path $scriptDir 'runs' }
# A full path: PresentMon and the other programs run from their own folders,
# so a relative one would point somewhere else for them.
$OutputDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
$started = Get-Date
$runName = 'PCDoctor-run-' + $started.ToString('yyyyMMdd-HHmmss')
$runDir = Join-Path $OutputDir $runName
try {
    New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "Cannot create the output folder $runDir : $($_.Exception.Message)" -ForegroundColor Red
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The folder for the result could not be created.'
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit 1
}

# ---- the checks every run does -----------------------------------------
Set-CheckProgress -Step 'specs' -Phase 'Reading PC specs' -Percent 5 -Force
Write-Step 'Reading PC specs ...'
$specs = Get-PCDoctorSpecs
# Laptops only: Windows' own battery report (PCDoctorBattery.psm1, docs/run-format.md battery_report).
if (-not (Test-CheckStop) -and ($null -ne $specs['battery'] -or @(Get-PCDoctorCim -ClassName 'Win32_Battery').Count -gt 0)) {
    Write-Step 'Reading the Windows battery report ...'
    try {
        Import-Module (Join-Path $scriptDir 'PCDoctorBattery.psm1') -Force -DisableNameChecking -ErrorAction Stop
        $specs['battery_report'] = Get-PCDoctorBatteryReport
        if ($specs['battery_report'] -and $specs['battery_report']['error']) { Add-Warning ('Battery report: ' + $specs['battery_report']['error']) }
    } catch { Add-Warning 'Battery report: PCDoctorBattery.psm1 could not be loaded.' }
}
# What to know before working on the PC: drive encryption, TPM, Secure Boot,
# activation, System Restore, free space (docs/run-format.md safety).
if (-not (Test-CheckStop)) {
    Set-CheckProgress -Step 'safety' -Phase 'Checking drive encryption, activation and System Restore' -Percent 25 -Force
    Write-Step 'Checking drive encryption, activation and System Restore ...'
    try {
        $specs['safety'] = Get-PCDoctorSafety
        foreach ($line in (Format-PCDoctorSafetyLines -Safety $specs['safety'])) {
            $log.Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $line))
            Write-Host "  ! $line" -ForegroundColor Yellow
        }
    } catch { $log.Add("Safety checks: $($_.Exception.Message)") }
}
# What starts with Windows, and the busiest programs right now (PCDoctorStartup.psm1, docs/run-format.md startup).
if (-not (Test-CheckStop)) {
    Set-CheckProgress -Step 'startup' -Phase 'Reading startup programs and what is running' -Percent 40 -Force
    Write-Step 'Reading startup programs and what is running ...'
    try {
        Import-Module (Join-Path $scriptDir 'PCDoctorStartup.psm1') -Force -DisableNameChecking -ErrorAction Stop
        $specs['startup'] = Get-PCDoctorStartup
        if ($specs['startup'] -and $specs['startup']['error']) { $log.Add('Startup programs: ' + $specs['startup']['error']) }
    } catch { Add-Warning 'Startup programs: PCDoctorStartup.psm1 could not be loaded.' }
}
Write-PCDoctorJson -Object $specs -Path (Join-Path $runDir 'specs.json')

# A check stopped early has no events.json or disks.json: the diagnosis then
# says those were not read, rather than "no crashes" or "no disk problems".
$eventDocument = $null
if (-not (Test-CheckStop)) {
    Set-CheckProgress -Step 'events' -Phase 'Reading hardware events' -Percent 55 -Force
    Write-Step "Reading hardware events from the last $EventDays days ..."
    $eventDocument = Get-PCDoctorEvents -Days $EventDays
    Write-PCDoctorJson -Object $eventDocument -Path (Join-Path $runDir 'events.json')
    foreach ($problem in @($eventDocument.errors)) { $log.Add("Event log: $problem") }
}

# Every error and warning, only when asked for (-AllEvents): events_all.json.
if ($AllEvents -and -not (Test-CheckStop)) {
    Write-Step "Reading every error and warning from the System, Application and Setup logs ..."
    $allEventsDocument = Get-PCDoctorAllEvents -Days $EventDays
    Write-PCDoctorCompactJson -Object $allEventsDocument -Path (Join-Path $runDir 'events_all.json')
    foreach ($problem in @($allEventsDocument.errors)) { $log.Add("Event log: $problem") }
    $log.Add("Event log: $(@($allEventsDocument.events).Count) errors and warnings kept in events_all.json")
}

$disks = $null
if (-not (Test-CheckStop)) {
    Set-CheckProgress -Step 'disks' -Phase 'Reading disk health' -Percent 80 -Force
    Write-Step 'Reading disk health ...'
    $disks = Get-PCDoctorDisks
    foreach ($problem in @($disks.warnings)) { Add-Warning $problem }
    $disks.Remove('warnings')
    Write-PCDoctorJson -Object $disks -Path (Join-Path $runDir 'disks.json')
}

# ---- the capture --------------------------------------------------------
$capture = $null
$temperatureDriver = $null
$lhmReader = $null
$pmFolder = $null
function Stop-TemperatureDriver {
    # Ends the sensor reader and removes the driver if this run installed it.
    # Runs once, at the end of the capture or when it is cut short (Ctrl+C).
    if ($script:lhmReader) { Stop-PCDoctorLhmReader -Reader $script:lhmReader; $script:lhmReader = $null }
    $driver = $script:temperatureDriver
    # install_started, not only a finished install: an install cut short by
    # Ctrl+C can still have put the driver in (review, 2026-11-30).
    if ($driver -and ($driver.installed_by_collector -or $driver.install_started) -and -not $driver.already_installed -and $null -eq $driver.removed) {
        Write-Step 'Removing the temperature driver (PawnIO) ...'
        $left = Uninstall-PCDoctorPawnIO -Installer $driver.installer_path -Inf $driver.package
        $driver.removed = [bool]$left.clean
        if ($left.clean) {
            if ($driver.installed_by_collector) { Write-Step 'The temperature driver is removed: nothing of it is left on this PC.' }
        } else { Add-Warning 'The temperature driver (PawnIO) could not be removed completely. PC Doctor tries again on its next run as administrator; or remove it in Settings > Apps > Installed apps > PawnIO.' }
    }
    if ($driver -and $driver.secure_folder) {
        Remove-Item -LiteralPath $driver.secure_folder -Recurse -Force -ErrorAction SilentlyContinue
        $driver.secure_folder = $null
    }
}

if ($Mode -eq 'Capture' -and -not (Test-CheckStop)) {
  try {
    $found = Find-PCDoctorPresentMon -ExplicitPath $PresentMonPath -ToolsDir (Join-Path $scriptDir 'tools') -Elevated:$isAdmin
    $presentMon = $found.Path
    if ($found.Problem) {
        Add-Warning $found.Problem
    } elseif (-not $presentMon -and -not $PresentMonPath -and -not $NoDownload) {
        # The download from a PC Doctor server and the release both carry
        # PresentMon. A copy from git does not, so fetch it here instead of
        # sending the person off to run another script. Get-Tools.ps1 keeps
        # the file only if it has the pinned SHA-256 and Intel's signature.
        Write-Step 'PresentMon (frame times) is not in this folder: fetching it from github.com and checking it ...'
        try { & (Join-Path $scriptDir 'Get-Tools.ps1') *>&1 | ForEach-Object { $log.Add("Get-Tools: $_") } } catch { $log.Add("Get-Tools: $($_.Exception.Message)") }
        $found = Find-PCDoctorPresentMon -ToolsDir (Join-Path $scriptDir 'tools') -Elevated:$isAdmin
        $presentMon = $found.Path
        if ($found.Problem) { Add-Warning $found.Problem }
    }
    if ($found.Problem) {
        $presentMon = $null   # reported above
    } elseif (-not $presentMon) {
        Add-Warning 'PresentMon could not be found or fetched, so frame times are skipped. Use the collector download from a release or a PC Doctor server, which includes it.'
    } elseif (-not $isAdmin) {
        Add-Warning 'PresentMon needs administrator rights to record frame times; it may record nothing.'
    }

    # Decide once where sensor readings come from.
    $nvidiaSmi = $null
    $gpuPrefix = $null
    $first = Get-PCDoctorLhmSensors -Url $LhmUrl
    if ($first) {
        $sensorSource = 'librehardwaremonitor'
        $gpuPrefix = Select-PCDoctorGpuPrefix $first
        # One snapshot of sensor names (no values that identify anyone), so a
        # wrong mapping on unusual hardware can be diagnosed later.
        Write-PCDoctorJson -Object @{ sensors = @($first | Select-Object SensorId, Type, @{ Name = 'Text'; Expression = { Protect-PCDoctorText -Text $_.Text -MaxLength 100 } }, Value) } -Path (Join-Path $runDir 'sensors_raw.json')
        Write-Step 'Sensors: LibreHardwareMonitor'
    } else {
        # No LibreHardwareMonitor running: read the sensors ourselves, through
        # the PawnIO driver - already on the PC, or installed now if allowed.
        $tempTools = $null
        $canFetch = $false
        if (-not $NoTemperatureDriver -and -not $driverBusy) {
            $tempTools = Get-PCDoctorTemperatureTools -CollectorDir $scriptDir
            # A copy from git has the pins but not the files: they can be
            # fetched, but only once the person has said yes.
            $canFetch = (-not $tempTools) -and (-not $NoDownload) -and
                (Test-Path -LiteralPath (Join-Path $scriptDir 'temperature-tools.json')) -and
                (Test-Path -LiteralPath (Join-Path $scriptDir 'Get-TemperatureTools.ps1'))
        }
        if ($tempTools -and $tempTools.Problem) { Add-Warning $tempTools.Problem; $tempTools = $null; $canFetch = $false }
        $noTemperatureReason = $null
        if ($NoTemperatureDriver) { $noTemperatureReason = 'it was switched off (-NoTemperatureDriver)' }
        elseif ($driverBusy) { $noTemperatureReason = 'another PC Doctor window (the monitor) is using the temperature driver; stop it and check again for CPU temperature' }
        elseif (-not ($tempTools -or $canFetch)) { $noTemperatureReason = 'the temperature driver files are not in this folder (use the collector download from a release or a PC Doctor server)' }
        elseif ($onArm) { $noTemperatureReason = 'the temperature driver is for x64 PCs; this PC has an ARM processor' }
        elseif (-not $isAdmin) { $noTemperatureReason = 'reading it needs administrator rights: start PCDoctor.cmd and allow them' }
        if (($tempTools -or $canFetch) -and $isAdmin -and -not $onArm) {
            $already = Test-PCDoctorPawnIOInstalled
            $temperatureDriver = [ordered]@{
                name = 'PawnIO'; version = $(if ($tempTools) { $tempTools.Version }); already_installed = $already
                asked = $false; installed_by_collector = $false; removed = $null; package = $null
                installer_path = $null; files_fetched = $false; install_started = $false; secure_folder = $null
            }
            $useDriver = $already
            if (-not $already) {
                if ($InstallTemperatureDriver) {
                    $useDriver = $true
                } elseif ($interactive) {
                    $temperatureDriver.asked = $true
                    Write-Host ''
                    Write-Host '  CPU temperature: Windows does not give it to programs. PC Doctor can install a' -ForegroundColor Cyan
                    Write-Host '  hardware-monitoring driver (PawnIO, signed through Microsoft) for this capture' -ForegroundColor Cyan
                    Write-Host '  and remove it when the capture ends. Close games with anti-cheat first.' -ForegroundColor Cyan
                    $answer = Read-PCDoctorAnswer -Prompt '  Install it for this capture? [y/N]'
                    $useDriver = ([string]$answer).Trim() -match '^(y|yes|j|ja|o|oui|s|si|sim)$'
                    $log.Add('Temperature driver question: answered ' + $(if ($useDriver) { 'yes' } elseif (([string]$answer).Trim()) { 'no' } else { 'with Enter only (no)' }))
                    if (-not $useDriver) { $noTemperatureReason = 'the temperature driver was not allowed' }
                } else {
                    $noTemperatureReason = 'the temperature driver is only installed when you say yes (or with -InstallTemperatureDriver)'
                }
            }
            if ($useDriver -and $already -and -not $tempTools) {
                # PawnIO is already here, but reading through it needs the
                # library files, which this copy lacks: a download, so ask
                # (review, 2026-11-30).
                if ($InstallTemperatureDriver) {
                    $useDriver = $true
                } elseif ($interactive) {
                    $temperatureDriver.asked = $true
                    $answer = Read-PCDoctorAnswer -Prompt '  PawnIO is already installed. Download the files PC Doctor needs to read CPU temperature through it (about 5 MB, every file checked)? [y/N]'
                    $useDriver = ([string]$answer).Trim() -match '^(y|yes|j|ja|o|oui|s|si|sim)$'
                    if (-not $useDriver) { $noTemperatureReason = 'the reader files were not downloaded' }
                } else {
                    $useDriver = $false
                    $noTemperatureReason = 'the reader files are not in this folder and are only downloaded after a yes (or with -InstallTemperatureDriver)'
                }
            }
            if ($useDriver -and -not $tempTools) {
                Write-Step 'Fetching the temperature driver files (about 5 MB; every file is checked) ...'
                try { & (Join-Path $scriptDir 'Get-TemperatureTools.ps1') *>&1 | ForEach-Object { $log.Add("Get-TemperatureTools: $_") } } catch { $log.Add("Get-TemperatureTools: $($_.Exception.Message)") }
                $tempTools = Get-PCDoctorTemperatureTools -CollectorDir $scriptDir
                if ($tempTools -and $tempTools.Problem) { Add-Warning $tempTools.Problem; $tempTools = $null }
                if ($tempTools) {
                    $temperatureDriver.version = $tempTools.Version
                    $temperatureDriver.files_fetched = $true
                } else {
                    $noTemperatureReason = 'the temperature driver files could not be fetched (see collector.log)'
                    $useDriver = $false
                }
            }
            # Everything that runs or loads as administrator is copied into a
            # folder only administrators can open, checked again there, and
            # used from there - not from the collector's folder, which may be a
            # USB stick or Downloads (review, 2026-11-30).
            $secure = $null
            if ($useDriver) {
                try {
                    $secure = Copy-PCDoctorTemperatureTools -Tools $tempTools
                    $temperatureDriver.secure_folder = $secure.Folder
                    $temperatureDriver.installer_path = $secure.Installer
                } catch {
                    $noTemperatureReason = "the temperature files did not pass their checks ($($_.Exception.Message))"
                    $useDriver = $false
                }
            }
            if (-not $already) {
                if ($useDriver) {
                    Write-Step "Installing the temperature driver (PawnIO $($tempTools.Version)) ..."
                    $temperatureDriver.install_started = $true
                    $package = Install-PCDoctorPawnIO -Installer $secure.Installer
                    if ($package) {
                        $temperatureDriver.installed_by_collector = $true
                        $temperatureDriver.package = $package
                    } else {
                        $noTemperatureReason = 'the temperature driver (PawnIO) could not be installed'
                        $useDriver = $false
                    }
                }
            }
            if ($useDriver) {
                $lhmReader = Start-PCDoctorLhmReader -LibraryDir $secure.LibraryDir -Folder $secure.Folder
                $wait = [System.Diagnostics.Stopwatch]::StartNew()
                # Starting it compiles a little code, opens the hardware and
                # reads every sensor once: allow time on a slow PC.
                while ($lhmReader -and -not $first -and $wait.Elapsed.TotalSeconds -lt 45) {
                    Start-Sleep -Milliseconds 500
                    $first = Get-PCDoctorLhmReaderSensors -Reader $lhmReader
                    if (-not $first -and $lhmReader.Process.HasExited) { break }
                }
                if ($first) {
                    $sensorSource = 'librehardwaremonitorlib'
                    $gpuPrefix = Select-PCDoctorGpuPrefix $first
                    Write-PCDoctorJson -Object @{ sensors = @($first | Select-Object SensorId, Type, @{ Name = 'Text'; Expression = { Protect-PCDoctorText -Text $_.Text -MaxLength 100 } }, Value) } -Path (Join-Path $runDir 'sensors_raw.json')
                    Write-Step 'Sensors: LibreHardwareMonitorLib through PawnIO'
                    $skippedFile = $lhmReader.OutFile + '.skipped'
                    if (Test-Path -LiteralPath $skippedFile) {
                        Write-Step ('  Sensor groups this PC could not open: ' + (Protect-PCDoctorText -Text ([System.IO.File]::ReadAllText($skippedFile)) -MaxLength 300))
                    }
                } else {
                    $noTemperatureReason = 'the temperature reader gave no sensors ({0})' -f (Get-PCDoctorLhmReaderProblem -Reader $lhmReader)
                    Stop-TemperatureDriver
                }
            }
        }
        if ($sensorSource -ne 'librehardwaremonitorlib') {
            $nvidiaSmi = Find-PCDoctorNvidiaSmi -Elevated:$isAdmin
            $sensorSource = $(if ($nvidiaSmi) { 'windows+nvidia-smi' } else { 'windows' })
            if ($nvidiaSmi) {
                # Cross-check, for the log only: the GPU temperature Windows'
                # own adapter counters give (what AMD and Intel cards rely on)
                # next to nvidia-smi's, on the same card.
                $check = Get-PCDoctorWindowsSample -NvidiaSmi $nvidiaSmi
                $windowsTemps = @(Get-PCDoctorGpuPerf | Where-Object { $null -ne $_.temperature_c } | ForEach-Object { '{0:0.0} C' -f $_.temperature_c })
                $log.Add(('GPU temperature cross-check: nvidia-smi {0}; Windows adapter counters {1}' -f
                    $(if ($null -ne $check['gpu_temp_c']) { '{0:0.0} C' -f $check['gpu_temp_c'] } else { 'none' }),
                    $(if ($windowsTemps.Count) { $windowsTemps -join ', ' } else { 'none' })))
            }
            if (-not $noTemperatureReason) { $noTemperatureReason = 'no temperature source answered' }
            Add-Warning "There is no CPU temperature in this run: $noTemperatureReason. LibreHardwareMonitor with Options > Remote Web Server > Run also works."
            if (-not $nvidiaSmi) {
                # Why no nvidia-smi, for the log: on 2026-11-29 the owner's PC
                # (RTX 5080) gave no nvidia-smi reading with nothing logged.
                foreach ($line in @(Get-PCDoctorNvidiaSmiReport -Elevated:$isAdmin)) { $log.Add("nvidia-smi: $line") }
            }
        }
    }

    if ($StartDelay -gt 0) {
        Write-Host ''
        Write-Host "  Switch to your game or stress test now. Capturing $Seconds seconds, starting in $StartDelay ..." -ForegroundColor Cyan
        for ($remaining = $StartDelay; $remaining -gt 0; $remaining--) {
            Write-Host ("`r  Starting in {0,2} s " -f $remaining) -NoNewline
            Start-Sleep -Seconds 1
        }
        Write-Host "`r  Capturing ...          "
    }

    # With LibreHardwareMonitor, the columns it left empty that Windows can
    # give are filled from Windows' counters for the same second. The main one
    # is cpu_perf_pct (CPU speed relative to rated speed, used by the
    # throttling checks): LibreHardwareMonitor has no such sensor, so it was
    # empty in every driver capture until 2026-12-01. Only the one _Total
    # processor counter is read, and only when a column it gives is empty.
    # How many samples took each column from Windows goes to the log.
    $windowsFilled = @{}
    $readSample = {
        $lhmSample = $null
        if ($sensorSource -eq 'librehardwaremonitor') {
            $lhmSample = ConvertTo-PCDoctorSample -Sensors (Get-PCDoctorLhmSensors -Url $LhmUrl) -GpuPrefix $gpuPrefix
        } elseif ($sensorSource -eq 'librehardwaremonitorlib') {
            $lhmSample = ConvertTo-PCDoctorSample -Sensors (Get-PCDoctorLhmReaderSensors -Reader $lhmReader) -GpuPrefix $gpuPrefix
        } else {
            return (Get-PCDoctorWindowsSample -NvidiaSmi $nvidiaSmi)
        }
        if (-not (Test-PCDoctorSampleNeeds -Sample $lhmSample -Columns (Get-PCDoctorWindowsCpuColumns))) { return $lhmSample }
        $merge = Merge-PCDoctorSample -Sample $lhmSample -Fallback (Get-PCDoctorWindowsCpuReading)
        foreach ($column in $merge.FilledFrom) { $windowsFilled[$column] = 1 + [int]$windowsFilled[$column] }
        return $merge.Sample
    }
    # Is anything running? Checked now, not after the capture: the first real
    # capture of this project recorded five minutes of an idle desktop.
    $loadSamples = New-Object System.Collections.Generic.List[object]
    $drawingReadings = New-Object System.Collections.Generic.List[object]
    foreach ($i in 1..3) { $loadSamples.Add((& $readSample)); $drawingReadings.Add((Get-PCDoctorDrawingProcess)); Start-Sleep -Milliseconds 700 }
    $load = Test-PCDoctorUnderLoad -Samples $loadSamples -DrawingProcesses $drawingReadings.ToArray()
    $waited = 0
    $waitEnd = $null
    if ($load.busy -eq $false -and $interactive) {
        Write-Host ''
        if ($load.game_in_front -eq $false) {
            Write-Host '  A program is drawing, but this window or a launcher is in front, not the game.' -ForegroundColor Yellow
            Write-Host '  Switch to your game: the capture begins by itself once the game is in front and drawing.' -ForegroundColor Yellow
        } else {
            # A game behind this window can stop drawing altogether (GTA V on
            # the owner's PC, 2026-12-08: its first frame came when it was
            # brought to the front), so it looks like nothing is running.
            Write-Host ("  No game is drawing in front yet ({0})." -f (Format-PCDoctorLoad $load)) -ForegroundColor Yellow
            Write-Host '  Start your game or stress test, or switch to it if it is already running:' -ForegroundColor Yellow
            Write-Host '  the capture begins by itself once it is in front and drawing.' -ForegroundColor Yellow
        }
        Write-Host '  Waiting up to 3 minutes. Press Enter only to capture anyway.' -ForegroundColor Yellow
        $waitEnd = 'time'
        $waitWatch = [System.Diagnostics.Stopwatch]::StartNew()
        while ($load.busy -eq $false -and $waitWatch.Elapsed.TotalSeconds -lt 180) {
            $pressed = $false
            try { while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq 'Enter') { $pressed = $true } } } catch { }
            if ($pressed) { $waitEnd = 'enter'; break }
            if (Test-CheckStop) { break }
            # Three fresh readings in a row, so one busy second (a loading
            # screen, a window opening) does not start the capture.
            $loadSamples.Clear()
            $drawingReadings.Clear()
            foreach ($i in 1..3) { $loadSamples.Add((& $readSample)); $drawingReadings.Add((Get-PCDoctorDrawingProcess)); Start-Sleep -Milliseconds 700 }
            $load = Test-PCDoctorUnderLoad -Samples $loadSamples -DrawingProcesses $drawingReadings.ToArray()
            Write-Host ("`r" + (Format-PCDoctorWaitLine -Load $load -SecondsLeft (180 - $waitWatch.Elapsed.TotalSeconds)) + '        ') -NoNewline
        }
        Write-Host ''
        $waited = [int]$waitWatch.Elapsed.TotalSeconds
        if ($load.busy -ne $false) { $waitEnd = 'load' }
        $log.Add(('Waited {0} s for the game; the wait ended by {1}' -f $waited, @{ enter = 'Enter (capture anyway)'; load = 'the game, in front and drawing'; time = 'the 3-minute limit' }[$waitEnd]))
    }
    if ($load.busy -eq $false -and $load.game_in_front -eq $false) {
        Add-Warning 'The game was not the window in front when the capture started: a program was drawing behind this window or a launcher. The frames may be from a menu, a launcher or nothing at all; switch to the game during the start delay next time.'
    } elseif ($load.busy -eq $false -and $waitEnd -eq 'enter') {
        Add-Warning ("The capture was started with Enter before a game was drawing in front ({0}). If the game was behind this window, the first seconds are from before it was played." -f (Format-PCDoctorLoad $load))
    } elseif ($load.busy -eq $false) {
        Add-Warning ("The PC looked idle when the capture started ({0}; no game was drawing and the loads were low). Without a game or stress test running, the performance checks have nothing to judge." -f (Format-PCDoctorLoad $load))
    } elseif ($load.busy) {
        Write-Step ("Under load ({0}): capturing." -f (Format-PCDoctorLoad $load))
    }

    $rawCsv = Join-Path $runDir 'presentmon_raw.csv'
    $pmOut = Join-Path $runDir 'presentmon_stdout.txt'
    $pmErr = Join-Path $runDir 'presentmon_stderr.txt'
    $pmProcess = $null
    $pmVersion = $null
    if ($presentMon) {
        try { $pmVersion = (Get-Item -LiteralPath $presentMon).VersionInfo.ProductVersion } catch { }
        # The standalone build carries no version resource; its file name does.
        if (-not $pmVersion -and (Split-Path -Leaf $presentMon) -match '(\d+\.\d+\.\d+)') { $pmVersion = $Matches[1] }
        $pmArguments = Get-PCDoctorPresentMonArguments -OutputFile $rawCsv -Seconds $Seconds -Process $Process
        if ($isAdmin) {
            # Run as administrator only from a secure copy, checked again there:
            # a DLL placed next to it on a USB stick would otherwise load
            # elevated (review, 2026-11-30).
            try {
                $pmFolder = New-PCDoctorSecureFolder -Prefix 'pcdoctor-pm'
                $presentMon = Copy-PCDoctorVerified -Path $presentMon -Folder $pmFolder -Publisher 'Intel Corporation'
            } catch {
                Add-Warning "PresentMon was not run: $($_.Exception.Message)"
                $presentMon = $null
            }
        }
    }
    if ($presentMon) {
        try {
            # PresentMon prints its banner on stderr. Its output goes to files:
            # merging it with 2>&1 turns that banner into a PowerShell error.
            $pmProcess = Start-Process -FilePath $presentMon -ArgumentList $pmArguments -WorkingDirectory (Split-Path -Parent $presentMon) -PassThru -NoNewWindow `
                -RedirectStandardOutput $pmOut -RedirectStandardError $pmErr -ErrorAction Stop
            $null = $pmProcess.Handle   # keeps the exit code readable after it ends
            Write-Step "Frame times: PresentMon $pmVersion"
        } catch {
            Add-Warning "PresentMon could not be started: $($_.Exception.Message)"
            $pmProcess = $null
        }
    }

    Write-Step "Capturing for $Seconds seconds ..."
    # Data rows only; the header and the game_foreground column are added once
    # PresentMon has said which program was the game.
    $rows = New-Object System.Collections.Generic.List[string]
    # Per sample, the process ID owning the foreground window ($null: unknown).
    # Only IDs are held, never names, and they are not written out.
    $foregroundIds = New-Object System.Collections.Generic.List[object]
    $interval = 1.0
    $selfProcess = $null
    try { $selfProcess = [System.Diagnostics.Process]::GetCurrentProcess() } catch { }
    $selfStart = Get-PCDoctorProcessUsage -Process $selfProcess
    $lhmStart = $(if ($lhmReader) { Get-PCDoctorProcessUsage -Process $lhmReader.Process } else { $null })
    $null = Get-PCDoctorForegroundProcessId   # compiles the helper before the clock starts
    $windowsFilled.Clear()   # count only the captured samples, not the load check's
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $tick = 0
    while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
        if (Test-CheckStop) { break }
        $elapsed = $watch.Elapsed.TotalSeconds
        # In a capture the step is $null and the percent is the capture's own.
        Set-CheckProgress -Step '' -Phase 'Capturing sensors and frame times' -Percent (100.0 * $elapsed / $Seconds) -RemainingSeconds ($Seconds - $elapsed)
        $sample = & $readSample
        $rows.Add((Format-PCDoctorSensorRow -ElapsedSeconds $elapsed -Sample $sample))
        $foregroundIds.Add((Get-PCDoctorForegroundProcessId))
        if ($interactive) {
            $percent = [int][math]::Min(100, 100 * $watch.Elapsed.TotalSeconds / $Seconds)
            Write-Progress -Activity 'PC Doctor capture' -Status ("{0:0} of {1} seconds" -f $watch.Elapsed.TotalSeconds, $Seconds) -PercentComplete $percent
        }
        $tick++
        $wait = ($tick * $interval) - $watch.Elapsed.TotalSeconds
        if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
    }
    $actualSeconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    # The collector's own cost: read now, before the children are stopped.
    $selfEnd = $(if ($selfProcess) { try { $selfProcess.Refresh() } catch { } ; Get-PCDoctorProcessUsage -Process $selfProcess } else { $null })
    $lhmEnd = $(if ($lhmReader) { Get-PCDoctorProcessUsage -Process $lhmReader.Process } else { $null })
    if ($interactive) { Write-Progress -Activity 'PC Doctor capture' -Completed }
    $sampleCount = $rows.Count
    if ($windowsFilled.Count -gt 0) {
        $log.Add('Columns filled from Windows counters where the sensors gave none: ' +
            (@($windowsFilled.Keys | Sort-Object | ForEach-Object { '{0} ({1} of {2} samples)' -f $_, $windowsFilled[$_], $sampleCount }) -join ', '))
    }
    # Written now, with game_foreground still empty, so the sensors are kept
    # even if the run is stopped while PresentMon finishes; rewritten below
    # once the game is known.
    $earlyLines = New-Object System.Collections.Generic.List[string]
    $earlyLines.Add((Get-PCDoctorSensorHeader))
    $earlyLines.AddRange([string[]](Add-PCDoctorForegroundColumn -Rows $rows.ToArray() -Flags @()))
    [System.IO.File]::WriteAllLines((Join-Path $runDir 'sensors.csv'), $earlyLines, (New-Object System.Text.UTF8Encoding($false)))

    $pmEnd = $null
    $pmInfo = [ordered]@{ used = $false; version = $pmVersion; file = $null; exit_code = $null; frames = 0; other_processes_removed = 0
        gpu_busy_seconds = $null; other_programs = @(); picked_by = $null; more_frames_elsewhere = $null }
    $targetProcess = $(if ($Process) { $Process } else { $null })
    $targetIds = @()
    if ($pmProcess) {
        Write-Step 'Waiting for PresentMon to finish ...'
        if ($script:checkStopped) {
            # Stopped early: PresentMon would run to the end of its time.
            if (-not $pmProcess.WaitForExit(2000)) { try { $pmProcess.Kill() } catch { } }
        } elseif (-not $pmProcess.WaitForExit(30000)) {
            Add-Warning 'PresentMon did not stop by itself and was closed.'
            try { $pmProcess.Kill() } catch { }
        }
        try { $pmInfo.exit_code = $pmProcess.ExitCode } catch { }
        $pmEnd = Get-PCDoctorProcessUsage -Process $pmProcess
        foreach ($file in @($pmOut, $pmErr)) {
            if (Test-Path -LiteralPath $file) {
                foreach ($line in @(Get-Content -LiteralPath $file -ErrorAction SilentlyContinue | Select-Object -First 15)) {
                    if ($line.Trim()) { $log.Add('PresentMon: ' + (Protect-PCDoctorText -Text $line -MaxLength 200)) }
                }
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
        if (Test-Path -LiteralPath $rawCsv) {
            $kept = Select-PCDoctorPresentMonRows -Path $rawCsv -Destination (Join-Path $runDir 'presentmon.csv') -Process $Process
            Remove-Item -LiteralPath $rawCsv -Force -ErrorAction SilentlyContinue
            if ($kept.frames -gt 0) {
                $pmInfo.used = $true
                $pmInfo.file = 'presentmon.csv'
                $pmInfo.frames = $kept.frames
                $pmInfo.other_processes_removed = $kept.other_processes_removed
                $pmInfo.gpu_busy_seconds = $kept.gpu_busy_seconds
                $pmInfo.other_programs = @($kept.other_programs)
                $pmInfo.picked_by = $kept.picked_by
                if ($kept.most_frames_elsewhere -gt $kept.frames) {
                    $pmInfo.more_frames_elsewhere = [ordered]@{ name = $kept.most_frames_elsewhere_name; frames = $kept.most_frames_elsewhere }
                }
                $targetProcess = $kept.application
                $targetIds = @($kept.process_ids)
                Write-Step ("Frame times: {0} frames from {1}" -f $kept.frames, $kept.application)
                if ($kept.picked_by -eq 'gpu_time' -and $kept.most_frames_elsewhere -gt $kept.frames) {
                    Write-Step ("  {0} drew more frames ({1}); {2} was kept because it used the GPU most. If that is not the game, run again with -Process game.exe." -f $kept.most_frames_elsewhere_name, $kept.most_frames_elsewhere, $kept.application)
                }
            } else {
                Remove-Item -LiteralPath (Join-Path $runDir 'presentmon.csv') -Force -ErrorAction SilentlyContinue
                if ($kept.unknown_layout) {
                    Add-Warning 'PresentMon wrote a file without the program column PC Doctor needs, so the frame times were left out (they would include every program on screen).'
                } else {
                    Add-Warning 'PresentMon recorded no frames. Was the game running and on screen during the capture?'
                }
            }
        } else {
            Add-Warning 'PresentMon wrote no frame-time file. Nothing was drawing to the screen during the capture, or it lacked administrator rights.'
        }
    }

    # sensors.csv, with game_foreground: was the game's window in front at
    # each sample? Matched by PresentMon's process IDs, or else by name (the
    # names are compared here and dropped).
    $foregroundFlags = ConvertTo-PCDoctorForegroundFlags -ProcessIds $foregroundIds.ToArray() -TargetIds $targetIds `
        -TargetName $targetProcess -ProcessNameOf {
            param($ProcessId)
            $found = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
            if ($found) { return $found.ProcessName }
            return $null
        }
    $foregroundIds.Clear()
    $sensorLines = New-Object System.Collections.Generic.List[string]
    $sensorLines.Add((Get-PCDoctorSensorHeader))
    $sensorLines.AddRange([string[]](Add-PCDoctorForegroundColumn -Rows $rows.ToArray() -Flags $foregroundFlags))
    [System.IO.File]::WriteAllLines((Join-Path $runDir 'sensors.csv'), $sensorLines, (New-Object System.Text.UTF8Encoding($false)))
    $foregroundSummary = Get-PCDoctorForegroundSummary -Flags $foregroundFlags

    Stop-TemperatureDriver
    $driverRecord = $null
    if ($temperatureDriver) {
        $driverRecord = [ordered]@{}
        foreach ($key in @('name', 'version', 'already_installed', 'asked', 'files_fetched', 'installed_by_collector', 'removed')) { $driverRecord[$key] = $temperatureDriver[$key] }
    }
    $overhead = $null
    try {
        $cores = [Environment]::ProcessorCount
        $overheadSeconds = [double]$actualSeconds
        $selfEntry = $null
        if ($selfEnd) {
            $selfEntry = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds $(if ($selfStart) { $selfStart.CpuSeconds } else { $null }) `
                -EndCpuSeconds $selfEnd.CpuSeconds -Seconds $overheadSeconds -ProcessorCount $cores -PeakWorkingSetBytes $selfEnd.PeakWorkingSetBytes
        }
        $pmEntry = $null
        if ($pmEnd) {
            $pmEntry = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 0 -EndCpuSeconds $pmEnd.CpuSeconds `
                -Seconds $overheadSeconds -ProcessorCount $cores -PeakWorkingSetBytes $pmEnd.PeakWorkingSetBytes
        }
        $lhmEntry = $null
        if ($lhmEnd) {
            $lhmEntry = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds $(if ($lhmStart) { $lhmStart.CpuSeconds } else { $null }) `
                -EndCpuSeconds $lhmEnd.CpuSeconds -Seconds $overheadSeconds -ProcessorCount $cores -PeakWorkingSetBytes $lhmEnd.PeakWorkingSetBytes
        }
        $overhead = ConvertTo-PCDoctorOverhead -Seconds $overheadSeconds -ProcessorCount $cores `
            -Collector $selfEntry -PresentMon $pmEntry -TemperatureReader $lhmEntry
        $overheadLine = 'PC Doctor itself used about {0}% of the CPU during the capture.' -f $overhead.total_avg_total_pct.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        Write-Step $overheadLine
        $log.Add($overheadLine)
    } catch {
        $log.Add('Could not measure the collector overhead: ' + $_.Exception.Message)
    }
    # The drawing program's name is kept only when it is the game that was
    # captured; any other program stays unnamed (review, 2026-11-30).
    $drawingRecorded = $null
    if ($load.drawing_process) {
        $drawingName = ([string]$load.drawing_process) -replace '(?i)\.exe$', ''
        $gameName = ([string]$targetProcess) -replace '(?i)\.exe$', ''
        $drawingRecorded = $(if ($gameName -and $drawingName -ieq $gameName) { $load.drawing_process } else { 'another program' })
    }
    $capture = [ordered]@{
        requested_seconds = $Seconds
        actual_seconds    = $actualSeconds
        target_process    = $targetProcess
        load_at_start     = [ordered]@{ busy = $load.busy; gpu_load_pct = $load.gpu_load_pct; cpu_load_pct = $load.cpu_load_pct; drawing_process = $drawingRecorded; drawing_3d_pct = $load.drawing_3d_pct; game_in_front = $load.game_in_front; waited_seconds = $waited }
        presentmon        = $pmInfo
        foreground        = $foregroundSummary
        temperature_driver = $driverRecord
        overhead          = $overhead
        sensors           = [ordered]@{
            source           = $sensorSource
            interval_seconds = $interval
            file             = 'sensors.csv'
            samples          = $sampleCount
        }
    }
  } finally {
    # Also when the capture is stopped with Ctrl+C: never leave the driver.
    Stop-TemperatureDriver
    if ($pmFolder) { Remove-Item -LiteralPath $pmFolder -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

# ---- manifest, log, zip -------------------------------------------------
$finished = Get-Date
$manifest = [ordered]@{
    schema_version    = Get-PCDoctorSchemaVersion
    run_id            = [guid]::NewGuid().ToString()
    collector         = [ordered]@{ name = 'pcdoctor-collector-ps'; version = $version; powershell = $PSVersionTable.PSVersion.ToString() }
    started_at        = ConvertTo-PCDoctorIsoTime $started
    finished_at       = ConvertTo-PCDoctorIsoTime $finished
    mode              = $Mode.ToLowerInvariant()
    label             = $Label
    capture           = $capture
    event_window_days = $EventDays
    is_admin          = $isAdmin
    # Warnings and log lines can carry Windows' own error text, which names
    # folders (C:\Users\<name>\Downloads) and the PC; scrub them all here
    # rather than at each place that adds one (security audit, 2026-12-10).
    warnings          = @($warnings | ForEach-Object { Protect-PCDoctorText -Text $_ -MaxLength 600 })
}
Write-PCDoctorJson -Object $manifest -Path (Join-Path $runDir 'manifest.json')
$logLines = @($log | ForEach-Object { Protect-PCDoctorText -Text $_ -MaxLength 2000 })
[System.IO.File]::WriteAllLines((Join-Path $runDir 'collector.log'), [string[]]$logLines, (New-Object System.Text.UTF8Encoding($false)))

$zipPath = $null
if (-not $NoZip) {
    $zipPath = Join-Path $OutputDir ($runName + '.zip')
    try {
        Compress-Archive -Path (Join-Path $runDir '*') -DestinationPath $zipPath -Force -ErrorAction Stop
    } catch {
        Add-Warning "Could not create the zip: $($_.Exception.Message)"
        $zipPath = $null
    }
}

# ---- full event logs (-ExportEventLogs): next to the run, never in the zip
if ($ExportEventLogs) {
    Write-Host ''
    $null = Save-PCDoctorEventLogs -OutputDir $OutputDir -Days $EventDays -WholeLog:$WholeEventLogs -Started $started -Open:$interactive
}

# ---- what was found, in plain numbers ----------------------------------
if ($eventDocument) {
    $summary = Get-PCDoctorEventSummary -EventDocument $eventDocument
    Write-Host ''
    Write-Host "  In the last $EventDays days:" -ForegroundColor Cyan
    $lines = @(
        @('Fatal/corrected hardware errors (WHEA)', $summary.whea_errors),
        @('Unexpected shutdowns (Kernel-Power 41)', $summary.unexpected_shutdowns),
        @('Thermal shutdowns', $summary.thermal_shutdowns),
        @('Blue screens', $summary.blue_screens),
        @('Disk / file-system error events', $summary.disk_errors),
        @('Graphics driver resets', $summary.display_resets),
        @('Failed memory tests', $summary.memory_test_failures)
    )
    foreach ($line in $lines) {
        $color = $(if ([int]$line[1] -gt 0) { 'Yellow' } else { 'Gray' })
        Write-Host ('    {0,-42} {1}' -f $line[0], $line[1]) -ForegroundColor $color
    }
    if (@($summary.stop_codes).Count -gt 0) {
        Write-Host ('    Stop codes: ' + (@($summary.stop_codes) -join ', ')) -ForegroundColor Yellow
    }
}
$unhealthy = @()
if ($disks) { $unhealthy = @($disks.physical_disks | Where-Object { $_.health_status -and $_.health_status -ne 'Healthy' }) }
foreach ($disk in $unhealthy) {
    Write-Host ("    Disk '{0}' reports health: {1}" -f $disk.name, $disk.health_status) -ForegroundColor Yellow
}
Write-Host ''
Write-Host "  Run folder: $runDir"
if ($zipPath) { Write-Host "  Zip file:   $zipPath" -ForegroundColor Green }

# ---- upload -------------------------------------------------------------
$uploadFailed = $false
if ($UploadUrl -and $zipPath) {
    Set-CheckProgress -Step 'upload' -Phase 'Sending the result' -Percent 95 -Force
    Write-Host "  Uploading to $UploadUrl ..."
    try {
        $answer = Send-PCDoctorRun -ZipPath $zipPath -Url $UploadUrl -Label $Label
        # A guest upload comes back with the key of a private link to this one run.
        $link = Get-PCDoctorResultLink -BaseUrl $UploadUrl -Answer $answer
        if (-not $link) {
            Write-Host '  Uploaded, but the server did not send back a usable link. Open the dashboard to see the run.' -ForegroundColor Yellow
        } elseif ($answer.share_key) {
            Write-Host "  Uploaded. Your private diagnosis link:" -ForegroundColor Green
            Write-Host "  $link" -ForegroundColor Green
            if ($isAdmin -and $ResultLinkFile -and (Write-PCDoctorResultLink -Path $ResultLinkFile -Link $link)) {
                # PCDoctor.cmd's first window (not elevated) opens it.
                Write-Host '  It opens in your browser now.'
            } elseif ($isAdmin) {
                # Never start a browser from an administrator process: copy the link instead.
                Write-Host '  Open it in your browser (it is not opened from here, because this window runs as administrator).'
            } elseif ([Environment]::UserInteractive -and -not $NonInteractive) {
                # ?sent=1: the page remembers this check for a later before and after.
                Start-Process ($link + '?sent=1')
            }
        } else {
            Write-Host "  Uploaded. Diagnosis: $link" -ForegroundColor Green
        }
        Write-Host ('  {0}: {1}' -f (ConvertTo-PCDoctorPrintable -Text ([string]$answer.run.verdict) -MaxLength 20).ToUpperInvariant(), (ConvertTo-PCDoctorPrintable -Text ([string]$answer.run.headline)))
    } catch {
        $uploadFailed = $true
        Write-Host "  Upload failed: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message)" -ForegroundColor Red
        Write-Host '  The zip is still on disk - drop it on the dashboard instead.'
    }
} elseif ($zipPath) {
    Write-Host '  Next: send this zip to whoever checks the PC, or drop it on the Runs page of the dashboard.'
    Write-Host '  (If the collector is on a USB stick, the zip is already on the stick.)'
}
# Show the zip in its folder, selected, so nobody has to look for it. Only
# with someone at the screen; a folder the collector made itself, never a
# link from a server (the browser is not opened from an administrator
# window, see above).
# Not after a successful upload: the result link is what matters then.
$uploaded = ($UploadUrl -and -not $uploadFailed)
if ($zipPath -and $interactive -and -not $uploaded -and (Test-Path -LiteralPath $zipPath)) {
    $reveal = Get-PCDoctorRevealArguments -Path $zipPath
    if ($reveal) {
        try {
            Start-Process -FilePath (Join-Path (Get-PCDoctorWindowsFolder) 'explorer.exe') -ArgumentList $reveal -WorkingDirectory (Get-PCDoctorSystemFolder) -ErrorAction Stop
            Write-Host '  The folder with the zip is open, with the zip selected.'
        } catch { }
    }
}
# The last progress write, for the PC Doctor window.
if (-not $zipPath -and -not $NoZip) {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The result was read but the zip could not be made.' -Live (ConvertTo-PCDoctorCheckProgressLive)
} else {
    $checkMessage = $(if ($script:checkStopped) { 'Stopped before the end, as asked. What was read is saved.' } else { 'Finished.' })
    if ($uploadFailed) { $checkMessage += ' The upload failed; the zip is still on this PC.' }
    Complete-PCDoctorProgress -Writer $progress -Outcome $(if ($script:checkStopped) { 'stopped' } else { 'ok' }) -Message $checkMessage `
        -ZipPath $zipPath -Live (ConvertTo-PCDoctorCheckProgressLive)
}
Write-Host ''
$env:PATH = $userPath
$env:PSModulePath = $userModulePath
if ($uploadFailed) { exit 2 }
exit 0
