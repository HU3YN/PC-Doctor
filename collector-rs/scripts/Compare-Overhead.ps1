<#
.SYNOPSIS
    What each collector costs while a game runs: the PowerShell collector
    against the Rust one (pcdoctor-capture.exe), on this PC, same game, same
    scene. Ends with a table ready for docs/results.md.

.DESCRIPTION
    Start the game first and stand somewhere repeatable (a menu scene or a
    benchmark run), then, in an administrator PowerShell window:

        powershell -ExecutionPolicy Bypass -File collector-rs\scripts\Compare-Overhead.ps1 -Process GTA5.exe

    It runs -Rounds rounds; each round captures once with each collector,
    the order alternating (PowerShell first in round 1, Rust first in round 2,
    ...), so neither always gets the warmer PC. Between captures it waits
    -PauseSeconds. Keep the game in front the whole time: about
    (BaselineRounds + Rounds x 2) x (Seconds + PauseSeconds), about 40 minutes
    with the defaults.

    Both use PresentMon from the collector's tools folder and the same sensor
    source: LibreHardwareMonitor if it is running (Options > Remote Web
    Server > Run), otherwise Windows' own counters. The PowerShell collector
    never installs its temperature driver here (-NoTemperatureDriver).

    From each run's manifest.json (capture.overhead, written by both
    collectors in the same shape) it takes the collector's own CPU use and
    peak memory and PresentMon's, and from presentmon.csv the average FPS and
    1% low over all of the game's frames (simpler than the dashboard's
    analysis, the same for both). Writes overhead.md and overhead.csv in
    -OutDir. The machine is described by hardware only (CPU, GPU, RAM, Windows
    build): no computer or user name.

.PARAMETER Process
    The game's program name, e.g. GTA5.exe (".exe" is added if missing).

.PARAMETER Rounds
    Captures per collector. Default 3.

.PARAMETER Seconds
    Length of each capture. Default 300.

.PARAMETER PauseSeconds
    Wait between captures. Default 30.

.PARAMETER BaselineRounds
    Captures with PresentMon alone (no collector) before the rounds, so the
    table shows the game's frame rate and PresentMon's own CPU use without
    either collector. Default 1; 0 skips it.

.PARAMETER StartIn
    Seconds before the first capture, to switch back to the game (it draws
    no frames while another window is in front). Default 15.

.PARAMETER RustExe
    pcdoctor-capture.exe. Default: next to this script, then
    collector-rs\target\release.

.PARAMETER CollectorDir
    The PowerShell collector's folder (with tools\PresentMon-*.exe).
    Default: collector next to collector-rs.

.PARAMETER OutDir
    Where the runs and the tables go. Default: overhead-<date> in the current folder.

.PARAMETER SkipAdminCheck
    For CI only: run even when not administrator.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Process,
    [ValidateRange(1, 20)]
    [int]$Rounds = 3,
    [ValidateRange(5, 3600)]
    [int]$Seconds = 300,
    [ValidateRange(0, 3600)]
    [int]$PauseSeconds = 30,
    [ValidateRange(0, 300)]
    [int]$StartIn = 15,
    [ValidateRange(0, 10)]
    [int]$BaselineRounds = 1,
    [string]$RustExe = '',
    [string]$CollectorDir = '',
    [string]$OutDir = '',
    [switch]$SkipAdminCheck
)

# Continue, not Stop: Windows PowerShell 5.1 turns a program's stderr into
# errors under Stop. Exit codes and files are checked instead.
$ErrorActionPreference = 'Continue'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Fail([string]$Text) {
    Write-Host "Stopped: $Text" -ForegroundColor Red
    exit 1
}

function Get-FrameStats([string]$Csv) {
    # Average FPS and 1% low (average FPS over the slowest 1% of frames),
    # computed the same way for both collectors' presentmon.csv.
    if (-not (Test-Path -LiteralPath $Csv)) { return $null }
    $rows = @(Import-Csv -LiteralPath $Csv)
    if ($rows.Count -eq 0) { return $null }
    $names = @($rows[0].PSObject.Properties.Name)
    $column = @('MsBetweenPresents', 'FrameTime') | Where-Object { $names -contains $_ } | Select-Object -First 1
    if (-not $column) { return $null }
    $times = New-Object System.Collections.Generic.List[double]
    foreach ($row in $rows) {
        $value = 0.0
        if ([double]::TryParse([string]$row.$column, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$value) -and $value -gt 0) {
            $times.Add($value)
        }
    }
    if ($times.Count -eq 0) { return $null }
    $sorted = $times.ToArray()
    [Array]::Sort($sorted)
    [Array]::Reverse($sorted)  # slowest first
    $total = 0.0; foreach ($t in $sorted) { $total += $t }
    $count = [Math]::Max(1, [int][Math]::Floor($sorted.Count * 0.01))
    $slow = 0.0; for ($i = 0; $i -lt $count; $i++) { $slow += $sorted[$i] }
    return [pscustomobject]@{
        frames  = $sorted.Count
        avg_fps = [Math]::Round(1000.0 * $sorted.Count / $total, 1)
        low_1   = [Math]::Round(1000.0 * $count / $slow, 1)
    }
}

function Read-Run([string]$Folder, [string]$Collector, [int]$Round) {
    $run = Get-ChildItem -LiteralPath $Folder -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $entry = [ordered]@{
        round = $Round; collector = $Collector; seconds = $null; sensors = $null; samples = $null
        collector_cpu_pct = $null; collector_peak_mb = $null; presentmon_cpu_pct = $null
        total_cpu_pct = $null; frames = $null; avg_fps = $null; low_1_fps = $null; note = ''
    }
    if (-not $run) { $entry.note = 'no run folder'; return [pscustomobject]$entry }
    try {
        $manifest = Get-Content -LiteralPath (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
    } catch { $entry.note = 'manifest.json unreadable'; return [pscustomobject]$entry }
    $capture = $manifest.capture
    $overhead = $capture.overhead
    $entry.seconds = $capture.actual_seconds
    $entry.sensors = $capture.sensors.source
    $entry.samples = $capture.sensors.samples
    if ($overhead) {
        if ($overhead.collector) {
            $entry.collector_cpu_pct = $overhead.collector.avg_total_pct
            $entry.collector_peak_mb = $overhead.collector.peak_working_set_mb
        }
        if ($overhead.presentmon) { $entry.presentmon_cpu_pct = $overhead.presentmon.avg_total_pct }
        $entry.total_cpu_pct = $overhead.total_avg_total_pct
    } else { $entry.note = 'no capture.overhead in the manifest' }
    $frames = Get-FrameStats (Join-Path $run.FullName 'presentmon.csv')
    if ($frames) {
        $entry.frames = $frames.frames; $entry.avg_fps = $frames.avg_fps; $entry.low_1_fps = $frames.low_1
    } elseif (-not $entry.note) { $entry.note = 'no frames of the game recorded' }
    return [pscustomobject]$entry
}

function Get-Machine {
    # Hardware only: never the computer or user name.
    $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $system = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $ram = if ($system) { [Math]::Round($system.TotalPhysicalMemory / 1GB, 1) } else { '?' }
    return ('{0} ({1} logical processors), {2}, {3} GB RAM, {4} build {5}' -f `
            $(if ($cpu) { $cpu.Name.Trim() } else { 'unknown CPU' }),
            $(if ($cpu) { $cpu.NumberOfLogicalProcessors } else { '?' }),
            $(if ($gpus) { $gpus -join ' + ' } else { 'unknown GPU' }),
            $ram,
            $(if ($os) { $os.Caption } else { 'Windows' }),
            $(if ($os) { $os.BuildNumber } else { '?' }))
}

function Format-Spread([object[]]$Values, [string]$Unit) {
    $numbers = @($Values | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
    if ($numbers.Count -eq 0) { return '-' }
    $mean = ($numbers | Measure-Object -Average).Average
    $min = ($numbers | Measure-Object -Minimum).Minimum
    $max = ($numbers | Measure-Object -Maximum).Maximum
    return ('{0:0.##}{3} ({1:0.##} to {2:0.##})' -f $mean, $min, $max, $Unit)
}

# ---- what to run --------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $SkipAdminCheck) {
    Fail 'PresentMon needs administrator rights to record frames. Right-click PowerShell, Run as administrator, and run this again.'
}
if ($Process -notmatch '\.exe$') { $Process = "$Process.exe" }
if ($Process -notmatch '^[A-Za-z0-9 ._()+-]+\.exe$') { Fail "'$Process' does not look like a program name, e.g. GTA5.exe." }

if (-not $RustExe) {
    foreach ($candidate in @((Join-Path $PSScriptRoot 'pcdoctor-capture.exe'), (Join-Path $repo 'collector-rs\target\release\pcdoctor-capture.exe'))) {
        if (Test-Path -LiteralPath $candidate) { $RustExe = $candidate; break }
    }
}
if (-not $RustExe -or -not (Test-Path -LiteralPath $RustExe)) {
    Fail 'pcdoctor-capture.exe was not found. Build it (cargo build --release in collector-rs) or put the one from CI next to this script, or give -RustExe.'
}
if (-not $CollectorDir) { $CollectorDir = Join-Path $repo 'collector' }
$collectScript = Join-Path $CollectorDir 'Collect-PCDoctor.ps1'
if (-not (Test-Path -LiteralPath $collectScript)) { Fail "The PowerShell collector is not in $CollectorDir (give -CollectorDir)." }
$presentMon = Get-ChildItem -LiteralPath (Join-Path $CollectorDir 'tools') -Filter 'PresentMon-*-x64.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $presentMon) { Fail "No PresentMon in $CollectorDir\tools. Run $CollectorDir\Get-Tools.ps1 once, or use the collector from the release zip." }
if (-not $OutDir) { $OutDir = Join-Path (Get-Location) ('overhead-' + (Get-Date).ToString('yyyyMMdd-HHmm')) }
$null = New-Item -ItemType Directory -Path $OutDir -Force
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$minutes = [Math]::Ceiling(($Rounds * 2 + $BaselineRounds) * ($Seconds + $PauseSeconds) / 60)
Write-Host "Comparing the collectors on $Process : $Rounds rounds of $Seconds s each, about $minutes minutes." -ForegroundColor Cyan
Write-Host "Keep the game in front and in the same scene. Results go to $OutDir"

# ---- the captures -------------------------------------------------------
if ($StartIn -gt 0) {
    Write-Host "Switch to the game now: the first capture starts in $StartIn seconds." -ForegroundColor Yellow
    for ($left = $StartIn; $left -gt 0; $left--) {
        Write-Host -NoNewline "`r  $left s  "
        Start-Sleep -Seconds 1
    }
    Write-Host ''
}
$results = New-Object System.Collections.Generic.List[object]
$first = $true

# The baseline: PresentMon alone, with the collector's own flags (the same
# ones Collect-PCDoctor.ps1 uses), so only the collectors' work differs.
if ($BaselineRounds -gt 0) {
    Import-Module (Join-Path $CollectorDir 'PCDoctorCollector.psm1') -Force -DisableNameChecking
    $logical = [int](Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).NumberOfLogicalProcessors
    if ($logical -lt 1) { $logical = [Environment]::ProcessorCount }
}
for ($base = 1; $base -le $BaselineRounds; $base++) {
    if (-not $first -and $PauseSeconds -gt 0) { Start-Sleep -Seconds $PauseSeconds }
    $first = $false
    $folder = Join-Path $OutDir ('baseline-{0}' -f $base)
    $null = New-Item -ItemType Directory -Path $folder -Force
    $csv = Join-Path $folder 'presentmon.csv'
    Write-Host ("Baseline {0}: PresentMon alone, {1} s ..." -f $base, $Seconds) -ForegroundColor Cyan
    $arguments = Get-PCDoctorPresentMonArguments -OutputFile $csv -Seconds $Seconds -Process $Process
    $entry = [ordered]@{
        round = $base; collector = 'baseline'; seconds = $Seconds; sensors = $null; samples = $null
        collector_cpu_pct = $null; collector_peak_mb = $null; presentmon_cpu_pct = $null
        total_cpu_pct = $null; frames = $null; avg_fps = $null; low_1_fps = $null; note = ''
    }
    try {
        $pm = Start-Process -FilePath $presentMon.FullName -ArgumentList $arguments -WorkingDirectory $presentMon.DirectoryName -PassThru -NoNewWindow -ErrorAction Stop
        $null = $pm.Handle  # keep a handle, so its CPU time can be read after it exits
        $pm.WaitForExit()
        $cpu = $pm.TotalProcessorTime.TotalSeconds
        $entry.presentmon_cpu_pct = [Math]::Round(100.0 * $cpu / $Seconds / $logical, 2)
        $entry.total_cpu_pct = $entry.presentmon_cpu_pct
    } catch { $entry.note = "PresentMon did not run: $($_.Exception.Message)" }
    $frames = Get-FrameStats $csv
    if ($frames) {
        $entry.frames = $frames.frames; $entry.avg_fps = $frames.avg_fps; $entry.low_1_fps = $frames.low_1
    } elseif (-not $entry.note) { $entry.note = 'no frames of the game recorded' }
    $results.Add([pscustomobject]$entry)
    Write-Host ('  PresentMon {0}%, {1} FPS average, {2} 1% low {3}' -f $entry.presentmon_cpu_pct, $entry.avg_fps, $entry.low_1_fps, $entry.note)
}

for ($round = 1; $round -le $Rounds; $round++) {
    $order = if ($round % 2 -eq 1) { @('powershell', 'rust') } else { @('rust', 'powershell') }
    foreach ($collector in $order) {
        if (-not $first -and $PauseSeconds -gt 0) {
            Write-Host "  waiting $PauseSeconds s ..."
            Start-Sleep -Seconds $PauseSeconds
        }
        $first = $false
        $folder = Join-Path $OutDir ('{0}-round{1}' -f $collector, $round)
        $null = New-Item -ItemType Directory -Path $folder -Force
        Write-Host ("Round {0}: {1} collector, {2} s ..." -f $round, $collector, $Seconds) -ForegroundColor Cyan
        if ($collector -eq 'powershell') {
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $collectScript -Mode Capture -Seconds $Seconds `
                -Process $Process -NonInteractive -StartDelay 0 -NoTemperatureDriver -NoZip `
                -OutputDir $folder -Label "overhead round $round" | Out-Host
        } else {
            & $RustExe --process $Process --seconds $Seconds --start-presentmon $presentMon.FullName `
                --no-zip --output-dir $folder --label "overhead round $round" | Out-Host
        }
        $result = Read-Run -Folder $folder -Collector $collector -Round $round
        $results.Add($result)
        Write-Host ('  collector {0}% of the CPU, PresentMon {1}%, {2} FPS average, {3} 1% low {4}' -f `
                $result.collector_cpu_pct, $result.presentmon_cpu_pct, $result.avg_fps, $result.low_1_fps, $result.note)
    }
}

# ---- the tables ---------------------------------------------------------
$results | Export-Csv -LiteralPath (Join-Path $OutDir 'overhead.csv') -NoTypeInformation -Encoding ASCII
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("### Collector overhead, $((Get-Date).ToString('yyyy-MM-dd'))")
$lines.Add('')
$lines.Add("- **Machine:** $(Get-Machine)")
$lines.Add("- **Game:** $Process, $BaselineRounds baseline capture(s) with PresentMon alone, then $Rounds rounds of $Seconds s per collector, order alternating, $PauseSeconds s between captures")
$lines.Add("- **PresentMon:** $($presentMon.Name) for both")
$sources = @($results | ForEach-Object { $_.sensors } | Where-Object { $_ } | Sort-Object -Unique)
$lines.Add("- **Sensor source:** $(if ($sources) { $sources -join ', ' } else { 'none recorded' })")
if ($sources.Count -gt 1) {
    $lines.Add('- **Not like for like:** the collectors read different sensor sources (the PowerShell collector also runs nvidia-smi without LibreHardwareMonitor). Run again with LibreHardwareMonitor running for a fair comparison.')
}
$lines.Add('')
$lines.Add('CPU figures are % of the whole CPU over the capture (capture.overhead). FPS over all of the game''s frames in presentmon.csv.')
$lines.Add('')
$lines.Add('| Collector | Collector CPU | Collector peak memory | PresentMon CPU | Average FPS | 1% low FPS |')
$lines.Add('|---|---|---|---|---|---|')
foreach ($collector in @('baseline', 'powershell', 'rust')) {
    $runs = @($results | Where-Object { $_.collector -eq $collector })
    if ($runs.Count -eq 0) { continue }
    $name = if ($collector -eq 'baseline') { 'none: PresentMon alone' } else { $collector }
    $lines.Add(('| {0} ({1} runs) | {2} | {3} | {4} | {5} | {6} |' -f $name, $runs.Count,
            (Format-Spread ($runs | ForEach-Object { $_.collector_cpu_pct }) '%'),
            (Format-Spread ($runs | ForEach-Object { $_.collector_peak_mb }) ' MB'),
            (Format-Spread ($runs | ForEach-Object { $_.presentmon_cpu_pct }) '%'),
            (Format-Spread ($runs | ForEach-Object { $_.avg_fps }) ''),
            (Format-Spread ($runs | ForEach-Object { $_.low_1_fps }) '')))
}
$lines.Add('')
$lines.Add('Mean (lowest to highest). A difference smaller than the run-to-run spread is no difference. The baseline row is the game with PresentMon alone: a collector whose FPS is within the baseline''s spread costs the game nothing measurable.')
$problems = @($results | Where-Object { $_.note })
if ($problems) {
    $lines.Add('')
    $lines.Add('Runs with a problem:')
    foreach ($problem in $problems) { $lines.Add("- round $($problem.round), $($problem.collector): $($problem.note)") }
}
$text = $lines -join "`r`n"
Set-Content -LiteralPath (Join-Path $OutDir 'overhead.md') -Value $text -Encoding ASCII
Write-Host ''
Write-Host $text
Write-Host ''
Write-Host "Wrote overhead.md and overhead.csv in $OutDir. Send overhead.md: it names the hardware only." -ForegroundColor Green
exit 0
