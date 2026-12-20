<#
.SYNOPSIS
    PC Doctor monitor: this PC's temperatures, loads, clocks and power, once a
    second, with an optional CPU load test.

.DESCRIPTION
    Reads the same sensors as a capture (LibreHardwareMonitor, the temporary
    temperature driver if you allow it, or Windows' own counters) once a
    second and shows them in this window. With -LiveUrl it also sends them to
    a PC Doctor dashboard's live page: the named readings every second and
    the full sensor list every 2 seconds. Only sensor numbers and the names
    of the parts they belong to are sent.

    It runs until you press Q, press Ctrl+C or close the window, or the live
    session ends. A temperature driver it installed is removed then (if the
    window is closed, a hidden helper removes it).

    Keys while it runs:
      L   CPU load test: every CPU thread at full load for -LoadSeconds,
          every result checked for calculation errors
      P   Power test: the same, while you run the graphics load test on the
          live page in the browser
      S   stop a running test early (its result is still saved)
      Q   quit

    A finished test is saved as a run (PCDoctor-stress-<date>.zip in the runs
    folder: manifest.json with the score and the error count, specs.json,
    events.json, disks.json, sensors.csv) that the dashboard diagnoses like
    any other. The PC Doctor window uploads it and opens the result;
    -UploadUrl uploads it from here. A browser is never opened from here.

    What is read and sent: docs/privacy.md

.PARAMETER LiveUrl
    The live samples address of a PC Doctor session,
    http://127.0.0.1:8080/api/live/<token>/samples. Plain http only to this
    PC or a private network address.

.PARAMETER LoadTest
    Start a test by itself 5 seconds after the monitor starts: Cpu or Power.

.PARAMETER LoadSeconds
    How long a load test runs. Default 300 (5 minutes).

.PARAMETER Label
    A note for the saved test run, e.g. "bench 3, after repaste". Never a
    customer's name.

.PARAMETER OutputDir
    Where test runs go. Default: a "runs" folder next to this script.

.PARAMETER UploadUrl
    A PC Doctor server to upload a finished test run to.

.PARAMETER InstallTemperatureDriver
    Install the temporary CPU-temperature driver (PawnIO) without asking. It
    is removed when the monitor stops.

.PARAMETER NoTemperatureDriver
    Never offer the temporary CPU-temperature driver.

.PARAMETER NoDownload
    Never fetch the temperature driver's files (a git copy lacks them).

.PARAMETER ExitAfterTest
    Stop the monitor once the test from -LoadTest is saved (for scripts).

.PARAMETER MaxSeconds
    Stop the monitor after this many seconds (0, the default: run until
    stopped).

.PARAMETER NonInteractive
    Ask nothing and read no keys (for scripts and tests).

.PARAMETER ProgressJson
    Set by the PC Doctor window: a file to write the readings and the load
    test's progress to, about once a second (docs/run-format.md, "Progress
    file"). Without a load test the phase is "monitoring".

.PARAMETER StopFile
    Set by the PC Doctor window: once this file exists, a running load test
    stops as if S was pressed (its result is still saved) and the monitor
    ends.

.EXAMPLE
    .\Watch-PCDoctor.ps1
    Shows the readings in this window until you press Q.

.EXAMPLE
    .\Watch-PCDoctor.ps1 -LoadTest Cpu -LoadSeconds 600 -UploadUrl http://192.168.1.20:8080
#>
[CmdletBinding()]
param(
    [string]$LiveUrl = '',
    [ValidateSet('None', 'Cpu', 'Power')]
    [string]$LoadTest = 'None',
    [ValidateRange(30, 3600)]
    [int]$LoadSeconds = 300,
    [string]$Label = '',
    [string]$OutputDir = '',
    [string]$UploadUrl = '',
    [string]$LhmUrl = 'http://localhost:8085',
    [switch]$InstallTemperatureDriver,
    [switch]$NoTemperatureDriver,
    [switch]$NoDownload,
    [switch]$ExitAfterTest,
    [ValidateRange(0, 86400)]
    [int]$MaxSeconds = 0,
    [switch]$NonInteractive,
    [string]$ProgressJson = '',
    [string]$StopFile = ''
)

$ErrorActionPreference = 'Continue'
# As in Collect-PCDoctor.ps1: as administrator, modules load only from
# Windows' own folder and Program Files, set before anything can load one.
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
        $env:PSModulePath = $PSHOME + '\Modules;' + $programFiles + '\PowerShell\Modules;' + $env:PSModulePath
    }
}
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $scriptDir 'PCDoctorCollector.psm1') -Force -DisableNameChecking
# For the PC Doctor window, which runs this with a hidden window.
$progress = New-PCDoctorProgressWriter -Path $ProgressJson -StopFile $StopFile -Kind 'cpu'
$script:progressOutcome = 'ok'
$script:progressMessage = ''
$script:lastZip = $null
$script:lastSummary = ''
trap {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ('The monitor stopped on an error: ' + $_.Exception.Message)
    break
}

$log = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$script:onStatusLine = $false

function Write-Note {
    # A message on its own line, below the readings line.
    param([string]$Text, [string]$Color = 'Gray')
    if ($script:onStatusLine) { Write-Host ''; $script:onStatusLine = $false }
    $log.Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text))
    Write-Host "  $Text" -ForegroundColor $Color
}

function Add-Warning {
    param([string]$Text)
    $warnings.Add($Text)
    Write-Note -Text "! $Text" -Color Yellow
}

$interactive = (-not $NonInteractive) -and [Environment]::UserInteractive
$version = Get-PCDoctorCollectorVersion
$isAdmin = Test-PCDoctorAdmin
$onArm = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64')
$userPath = $env:PATH
if ($isAdmin) {
    $safePath = Get-PCDoctorSafePath
    if ($safePath) { $env:PATH = $safePath }
}
try { $Host.UI.RawUI.WindowTitle = 'PC Doctor monitor' } catch { }

Write-Host ''
Write-Host "PC Doctor monitor $version" -ForegroundColor Cyan
Write-Host 'Read-only, like the collector: it reads sensors and changes nothing on this PC.'
Write-Host '(One exception, only if you allow it: a temperature driver, removed again when the monitor stops.)'
Write-Host ''

if ($LiveUrl -and -not (Test-PCDoctorLiveUrl -Url $LiveUrl)) {
    Write-Host '  That live address is not one PC Doctor sends to (http only to this PC or a private address, https otherwise, /api/live/<token>/samples).' -ForegroundColor Red
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'That live address is not one PC Doctor sends to.'
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit 1
}
if ($UploadUrl -and $UploadUrl -cnotmatch '^https?://[A-Za-z0-9.:\[\]-]+/?\z') {
    Write-Host '  The upload address must be http(s)://host[:port] with nothing after it.' -ForegroundColor Red
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The upload address must be http(s)://host[:port] with nothing after it.'
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit 1
}

# The temperature driver lock: a second monitor must neither take the first
# one's driver for a leftover nor install one the first would then remove.
# Held while this monitor is responsible for a driver it installed.
$driverLock = $null
$driverBusy = $false
if ($isAdmin) {
    $driverLock = Enter-PCDoctorDriverLock
    if ($driverLock.Busy) {
        Write-Note 'Another PC Doctor window is using the temperature driver. Waiting up to 20 seconds for it ...'
        $driverLock = Enter-PCDoctorDriverLock -WaitMilliseconds 20000
    }
    $driverBusy = [bool]$driverLock.Busy
    if ($driverBusy) { Add-Warning 'Another PC Doctor window is using the temperature driver, so this monitor reads without it (no CPU temperature). Close the other window and start the monitor again.' }
}

# A capture or monitor cut short can leave the driver it installed.
if ($isAdmin -and -not $driverBusy -and (Test-PCDoctorPawnIOLeftBehind)) {
    Write-Note 'Removing the temperature driver (PawnIO) an earlier PC Doctor run installed and could not remove ...'
    $earlierTools = Get-PCDoctorTemperatureTools -CollectorDir $scriptDir
    $earlierCopy = $null
    if ($earlierTools -and -not $earlierTools.Problem) {
        try { $earlierCopy = Copy-PCDoctorTemperatureTools -Tools $earlierTools } catch { $log.Add("Earlier driver cleanup: $($_.Exception.Message)") }
    }
    $left = Uninstall-PCDoctorPawnIO -Installer $(if ($earlierCopy) { $earlierCopy.Installer })
    if ($earlierCopy) { Remove-Item -LiteralPath $earlierCopy.Folder -Recurse -Force -ErrorAction SilentlyContinue }
    if ($left.clean) { Write-Note 'Removed.' }
    else { Add-Warning 'The temperature driver (PawnIO) from an earlier run could not be removed completely. Remove it in Settings > Apps > Installed apps > PawnIO.' }
}
if (-not $isAdmin) {
    Add-Warning 'Not running as administrator: no CPU temperature through the temperature driver. Start it from the PC Doctor window to be asked for administrator rights.'
}

if (-not $OutputDir) { $OutputDir = Join-Path $scriptDir 'runs' }
$OutputDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
$Label = Protect-PCDoctorText -Text $Label -MaxLength 200

$ask = $null
if ($interactive) {
    $ask = {
        param($What)
        Write-Host ''
        if ($What -eq 'download') {
            $answer = Read-PCDoctorAnswer -Prompt '  PawnIO is already installed. Download the files PC Doctor needs to read CPU temperature through it (about 5 MB, every file checked)? [y/N]'
        } else {
            Write-Host '  CPU temperature: Windows does not give it to programs. PC Doctor can install a' -ForegroundColor Cyan
            Write-Host '  hardware-monitoring driver (PawnIO, signed through Microsoft) while the monitor' -ForegroundColor Cyan
            Write-Host '  runs and remove it when it stops. Close games with anti-cheat first.' -ForegroundColor Cyan
            $answer = Read-PCDoctorAnswer -Prompt '  Install it while the monitor runs? [y/N]'
        }
        return (([string]$answer).Trim() -match '^(y|yes|j|ja|o|oui|s|si|sim)$')
    }
}

$script:logShown = 0
function Show-SourceLog {
    # Lines the sensor functions logged since the last call, shown here.
    param($State)
    if (-not $State) { return }
    while ($script:logShown -lt $State.Log.Count) {
        $line = $State.Log[$script:logShown]
        $script:logShown++
        if ($line.StartsWith('WARNING: ')) { Add-Warning $line.Substring(9) }
        elseif ($line.StartsWith('Get-TemperatureTools:')) { $log.Add($line) }
        else { Write-Note $line }
    }
}

# ---- the load test -------------------------------------------------------
$script:test = $null

function Start-Test {
    param([ValidateSet('cpu', 'power')][string]$Kind, [double]$Elapsed)
    if ($script:test) { return }
    $threads = Start-PCDoctorLoadTest
    $script:test = @{
        Kind = $Kind; Started = (Get-Date); StartElapsed = $Elapsed; Threads = $threads
        Rows = (New-Object System.Collections.Generic.List[string])
        Samples = (New-Object System.Collections.Generic.List[hashtable])
        StoppedEarly = $false
    }
    $minutes = [math]::Round($LoadSeconds / 60.0, 1)
    if ($Kind -eq 'power') {
        Write-Note ("Power test started: all {0} CPU threads at full load for {1} min." -f $threads, $minutes) -Color Cyan
        Write-Note 'Now start the graphics load test on the live page in the browser, so the CPU and the graphics card are loaded together.' -Color Cyan
        Write-Note 'Watch the power, temperatures and fans. Press S to stop early (the result is still saved).' -Color Cyan
    } else {
        Write-Note ("CPU load test started: all {0} threads at full load for {1} min, every result checked for errors." -f $threads, $minutes) -Color Cyan
        Write-Note 'Watch the temperatures. Press S to stop early (the result is still saved).' -Color Cyan
    }
    $kernel = Get-PCDoctorLoadTestStatus
    if ($kernel -and $kernel.Load) { Write-Note ('Load: {0} math, {1} number(s) per instruction (load test version {2}).' -f $kernel.Load, $kernel.Lanes, $kernel.LoadVersion) }
}

function Save-StressRun {
    # Writes the finished test as a run folder and zip; returns the zip's
    # path, or $null.
    param($Test, $Status, [double]$EndElapsed)
    $started = $Test.Started
    $finished = Get-Date
    $runName = 'PCDoctor-stress-' + $started.ToString('yyyyMMdd-HHmmss')
    $runDir = Join-Path $OutputDir $runName
    try { New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop | Out-Null } catch {
        Add-Warning "Cannot create the output folder: $($_.Exception.Message)"
        return $null
    }
    Write-Note 'Saving the result (specs, hardware events, disk health) ...'
    Write-PCDoctorJson -Object (Get-PCDoctorSpecs) -Path (Join-Path $runDir 'specs.json')
    $eventDocument = Get-PCDoctorEvents -Days 30
    Write-PCDoctorJson -Object $eventDocument -Path (Join-Path $runDir 'events.json')
    $disks = Get-PCDoctorDisks
    foreach ($problem in @($disks.warnings)) { $log.Add("Disks: $problem") }
    $disks.Remove('warnings')
    Write-PCDoctorJson -Object $disks -Path (Join-Path $runDir 'disks.json')
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Get-PCDoctorSensorHeader))
    $lines.AddRange([string[]](Add-PCDoctorForegroundColumn -Rows $Test.Rows.ToArray() -Flags @()))
    [System.IO.File]::WriteAllLines((Join-Path $runDir 'sensors.csv'), $lines, (New-Object System.Text.UTF8Encoding($false)))

    $samples = $Test.Samples.ToArray()
    $result = ConvertTo-PCDoctorStressResult -Kind $Test.Kind -RequestedSeconds $LoadSeconds -Seconds $Status.Seconds `
        -Units $Status.Units -Errors $Status.Errors -FirstErrorSeconds $Status.FirstErrorSeconds -StoppedEarly $Test.StoppedEarly `
        -PeakCpuPowerW (Get-PCDoctorSamplePeak -Samples $samples -Column 'cpu_power_w') `
        -PeakGpuPowerW (Get-PCDoctorSamplePeak -Samples $samples -Column 'gpu_power_w') `
        -Load $Status.Load -Lanes $Status.Lanes
    # The Monitor page lists the result with the session's other load tests.
    if ($live) { Send-PCDoctorLiveBatch -Live $live -Lines @(ConvertTo-PCDoctorLiveBenchmarkLine -Result $result -StartSeconds $Test.StartElapsed -EndSeconds $EndElapsed) }
    $runWarnings = New-Object System.Collections.Generic.List[string]
    foreach ($warning in $warnings) { $runWarnings.Add($warning) }
    if ($Test.StoppedEarly) { $runWarnings.Add(('The load test was stopped after {0:0} of {1} seconds.' -f $Status.Seconds, $LoadSeconds)) }
    $driverRecord = $null
    if ($script:state -and $script:state.Driver) {
        # The driver is still in use while the monitor runs: removed stays
        # empty here, and the monitor removes it when it stops.
        $driverRecord = [ordered]@{}
        foreach ($key in @('name', 'version', 'already_installed', 'asked', 'files_fetched', 'installed_by_collector', 'removed')) { $driverRecord[$key] = $script:state.Driver[$key] }
    }
    $runLabel = $Label
    if (-not $runLabel) { $runLabel = '{0}, {1:0} min' -f $(if ($Test.Kind -eq 'power') { 'Power test' } else { 'CPU load test' }), ($LoadSeconds / 60.0) }
    $manifest = [ordered]@{
        schema_version    = Get-PCDoctorSchemaVersion
        run_id            = [guid]::NewGuid().ToString()
        collector         = [ordered]@{ name = 'pcdoctor-collector-ps'; version = $version; powershell = $PSVersionTable.PSVersion.ToString() }
        started_at        = ConvertTo-PCDoctorIsoTime $started
        finished_at       = ConvertTo-PCDoctorIsoTime $finished
        mode              = 'stress'
        label             = $runLabel
        capture           = [ordered]@{
            requested_seconds  = $LoadSeconds
            actual_seconds     = [math]::Round($EndElapsed - $Test.StartElapsed, 1)
            target_process     = $null
            presentmon         = [ordered]@{ used = $false; frames = 0 }
            temperature_driver = $driverRecord
            sensors            = [ordered]@{ source = $script:state.Source; interval_seconds = 1.0; file = 'sensors.csv'; samples = $Test.Rows.Count }
        }
        stress_test       = $result
        event_window_days = 30
        is_admin          = $isAdmin
        warnings          = @($runWarnings | ForEach-Object { Protect-PCDoctorText -Text $_ -MaxLength 600 })
    }
    Write-PCDoctorJson -Object $manifest -Path (Join-Path $runDir 'manifest.json')
    $logLines = @($log | ForEach-Object { Protect-PCDoctorText -Text $_ -MaxLength 2000 })
    [System.IO.File]::WriteAllLines((Join-Path $runDir 'collector.log'), [string[]]$logLines, (New-Object System.Text.UTF8Encoding($false)))
    $zipPath = Join-Path $OutputDir ($runName + '.zip')
    try {
        Compress-Archive -Path (Join-Path $runDir '*') -DestinationPath $zipPath -Force -ErrorAction Stop
    } catch {
        Add-Warning "Could not create the zip: $($_.Exception.Message)"
        return $null
    }
    $score = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0}', $result.units_per_second)
    $perThread = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0}', ($result.units_per_second / [math]::Max(1, $result.threads)))
    Write-Note ("Score: {0} work units per second ({1} per thread, {2} threads)." -f $score, $perThread, $result.threads) -Color Green
    if ($result.errors -gt 0) {
        Write-Note ("{0} calculation error(s): this CPU is not stable under full load (overclock, undervolt, RAM, power or heat)." -f $result.errors) -Color Red
    } else {
        Write-Note 'No calculation errors.' -Color Green
    }
    if ($null -ne $result.peak_cpu_power_w -or $null -ne $result.peak_gpu_power_w) {
        Write-Note ('Peak power: CPU {0}, GPU {1}.' -f $(if ($null -ne $result.peak_cpu_power_w) { "$($result.peak_cpu_power_w) W" } else { 'no reading' }), $(if ($null -ne $result.peak_gpu_power_w) { "$($result.peak_gpu_power_w) W" } else { 'no reading' }))
    }
    Write-Note "Saved: $zipPath"
    $script:lastSummary = $(if ($result.errors -gt 0) { "$($result.errors) calculation error(s): this CPU is not stable under full load." } else { 'No calculation errors.' })
    $script:lastSummary = ('Score {0} work units per second. ' -f $score) + $script:lastSummary
    return $zipPath
}

function Stop-Test {
    # Ends the running test, saves it and (with -UploadUrl) uploads it.
    param([bool]$Early, [double]$Elapsed)
    $test = $script:test
    if (-not $test) { return }
    $status = Stop-PCDoctorLoadTest
    $script:test = $null
    $test.StoppedEarly = $Early
    $zip = Save-StressRun -Test $test -Status $status -EndElapsed $Elapsed
    if ($zip) { $script:lastZip = $zip }
    if ($zip -and $UploadUrl) {
        Write-Note "Uploading to $UploadUrl ..."
        try {
            $answer = Send-PCDoctorRun -ZipPath $zip -Url $UploadUrl -Label ''
            $link = Get-PCDoctorResultLink -BaseUrl $UploadUrl -Answer $answer
            if ($link) { Write-Note "Uploaded. Diagnosis: $link (open it in your browser)" -Color Green }
            else { Write-Note 'Uploaded. Open the dashboard to see the run.' -Color Green }
        } catch {
            Write-Note "Upload failed: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message). The zip is still on disk." -Color Red
        }
    } elseif ($zip) {
        Write-Note 'The PC Doctor window uploads it and opens the diagnosis; otherwise drop the zip on the Runs page.'
    }
}

# ---- the monitor ---------------------------------------------------------
$script:state = $null
$live = $null
$exitCode = 0
try {
    if ($LiveUrl) { $live = New-PCDoctorLiveClient -Url $LiveUrl }
    Write-Note 'Finding the sensors ...'
    $script:state = Open-PCDoctorSensorSource -CollectorDir $scriptDir -LhmUrl $LhmUrl -InstallDriver:$InstallTemperatureDriver `
        -NoDriver:$NoTemperatureDriver -NoDownload:$NoDownload -Elevated:$isAdmin -OnArm:$onArm -DriverBusy:$driverBusy -Ask $ask
    Show-SourceLog $script:state
    # Not responsible for a driver: let another PC Doctor window use it.
    if (-not ($script:state.Driver -and $script:state.Driver.install_started -and $null -eq $script:state.Driver.removed)) {
        Exit-PCDoctorDriverLock -Lock $driverLock
    }
    Write-Host ''
    if ($live) { Write-Note 'Sending the readings to the live page in your browser.' }
    if ($interactive) { Write-Note 'Keys: L = CPU load test, P = power test, S = stop the test, Q = quit.' -Color Cyan }

    $pending = $LoadTest.ToLowerInvariant()
    $quit = $false
    $lastTree = -10.0
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $tick = 0
    while ($true) {
        $elapsed = $watch.Elapsed.TotalSeconds
        $stopEarly = $false
        if ($interactive) {
            # Only the keys are read in here: the catch is for a console
            # without keys, and must not swallow a failed save (S).
            try {
                while ([Console]::KeyAvailable) {
                    switch ([Console]::ReadKey($true).Key) {
                        'L' { if (-not $script:test) { $pending = 'cpu' } }
                        'P' { if (-not $script:test) { $pending = 'power' } }
                        'S' { if ($script:test) { $stopEarly = $true } }
                        'Q' { $quit = $true }
                    }
                }
            } catch { }
        }
        # The PC Doctor window's Stop: as S, then the monitor ends.
        if (-not $quit -and (Test-PCDoctorStopRequested -Writer $progress)) {
            if ($script:test) { $stopEarly = $true }
            $pending = 'none'
            $quit = $true
            $script:progressOutcome = 'stopped'
        }
        if ($stopEarly -and $script:test) { Stop-Test -Early $true -Elapsed $elapsed }
        if ($pending -ne 'none' -and -not $script:test -and ($elapsed -ge 5 -or $LoadTest -eq 'None')) {
            Start-Test -Kind $pending -Elapsed $elapsed
            $pending = 'none'
        }

        $reading = Read-PCDoctorSensorSample -State $script:state
        $sample = $reading.Sample
        $extra = [ordered]@{ load_test = 0 }
        if ($script:test) {
            $status = Get-PCDoctorLoadTestStatus
            $testSeconds = $elapsed - $script:test.StartElapsed
            $script:test.Rows.Add((Format-PCDoctorSensorRow -ElapsedSeconds $testSeconds -Sample $sample))
            $script:test.Samples.Add($sample)
            $extra = ConvertTo-PCDoctorLoadTestExtra -Status $status -Kind $script:test.Kind -LoadSeconds $LoadSeconds
        }

        $lines = New-Object System.Collections.Generic.List[string]
        $line = ConvertTo-PCDoctorLiveSensorLine -Seconds $elapsed -Sample $sample -Extra $extra
        if ($line) { $lines.Add($line) }
        if ($reading.Sensors -and ($elapsed - $lastTree) -ge 2) {
            $lastTree = $elapsed
            $tree = ConvertTo-PCDoctorLiveTreeLine -Seconds $elapsed -Hardware (ConvertTo-PCDoctorSensorTree -Sensors $reading.Sensors)
            if ($tree) { $lines.Add($tree) }
        }
        if ($live) {
            $problemBefore = $live.Problem
            Send-PCDoctorLiveBatch -Live $live -Lines $lines.ToArray()
            if ($live.Problem -and $live.Problem -ne $problemBefore -and -not $live.Gone) { Write-Note "Live page: $($live.Problem). The monitor carries on." -Color Yellow }
        }

        $status = $null
        if ($script:test) { $status = Get-PCDoctorLoadTestStatus }
        if ($status) {
            $testName = $(if ($script:test.Kind -eq 'power') { 'Power test' } else { 'CPU load test' })
            Write-PCDoctorProgress -Writer $progress -Phase $testName -Percent (100.0 * [double]$status.Seconds / $LoadSeconds) `
                -RemainingSeconds ($LoadSeconds - [double]$status.Seconds) -Live (ConvertTo-PCDoctorCpuProgressLive -Status $status -Sample $sample)
        } elseif ($pending -ne 'none') {
            Write-PCDoctorProgress -Writer $progress -Phase 'Starting the load test' -Percent 0 -RemainingSeconds ($LoadSeconds + [math]::Max(0.0, 5.0 - $elapsed)) `
                -Live (ConvertTo-PCDoctorCpuProgressLive -Sample $sample)
        } else {
            $monitorLeft = $(if ($MaxSeconds -gt 0) { [math]::Max(0.0, $MaxSeconds - $elapsed) } else { $null })
            Write-PCDoctorProgress -Writer $progress -Phase 'monitoring' -RemainingSeconds $monitorLeft -Live (ConvertTo-PCDoctorCpuProgressLive -Sample $sample)
        }
        $text = Format-PCDoctorMonitorLine -Sample $sample
        if ($status) {
            $secondsLeft = [int][math]::Floor([math]::Max(0, $LoadSeconds - $status.Seconds))
            $text += (' | {0} {1}:{2:00} left, {3} errors' -f $(if ($script:test.Kind -eq 'power') { 'power test' } else { 'CPU test' }),
                [int][math]::Floor($secondsLeft / 60), ($secondsLeft % 60), (Get-PCDoctorLoadTestErrorCount -Status $status))
        }
        # One line, rewritten each second: cut to the window's width so it
        # never wraps.
        $width = 100
        try { $width = [math]::Max(40, [Console]::WindowWidth - 3) } catch { }
        if ($text.Length -gt $width) { $text = $text.Substring(0, $width) }
        Write-Host ("`r  " + $text.PadRight($width)) -NoNewline
        $script:onStatusLine = $true
        Show-SourceLog $script:state

        if ($status -and $status.Seconds -ge $LoadSeconds) {
            Stop-Test -Early $false -Elapsed $elapsed
            if ($ExitAfterTest) { $quit = $true }
        }
        if ($quit -and $script:test) { Stop-Test -Early $true -Elapsed $elapsed }
        if ($live -and $live.Gone -and -not $script:test) {
            Write-Note 'The live session has ended (closed on the dashboard, or 6 hours passed). Stopping.'
            break
        }
        if ($MaxSeconds -gt 0 -and $elapsed -ge $MaxSeconds -and -not $script:test) { break }
        if ($quit) { break }
        $tick++
        $wait = $tick - $watch.Elapsed.TotalSeconds
        if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
        else { $tick = [int][math]::Ceiling($watch.Elapsed.TotalSeconds) }
    }
} catch {
    $exitCode = 1
    $script:progressOutcome = 'error'
    $script:progressMessage = 'The monitor stopped on an error: ' + $_.Exception.Message
    Write-Note "The monitor stopped: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message)" -Color Red
} finally {
    # Also on Ctrl+C: stop the test threads and never leave the driver.
    if ($script:test) { $null = Stop-PCDoctorLoadTest; $script:test = $null; Write-Note 'The load test was stopped before it finished; nothing was saved.' -Color Yellow }
    if (-not (Close-PCDoctorSensorSource -State $script:state)) { $exitCode = 2 }
    Exit-PCDoctorDriverLock -Lock $driverLock
    Show-SourceLog $script:state
    Close-PCDoctorLiveClient -Live $live
    # The last progress write, for the PC Doctor window.
    $outcome = $script:progressOutcome
    $message = $script:progressMessage
    if ($outcome -ne 'error') {
        if ($LoadTest -ne 'None' -and $script:lastZip) {
            $message = $script:lastSummary
            if ($outcome -eq 'stopped') { $message = 'Stopped before the end, as asked; the result so far is saved. ' + $message }
        } elseif ($LoadTest -ne 'None' -and $outcome -eq 'stopped') {
            $message = 'Stopped before the load test began; nothing was saved.'
        } elseif ($LoadTest -ne 'None') {
            $outcome = 'error'
            $message = 'The load test result could not be saved.'
        } else {
            $message = 'The monitor has stopped.'
        }
    }
    if ($exitCode -eq 2) { $message += ' The temperature driver could not be removed completely; remove PawnIO in Settings > Apps.' }
    Complete-PCDoctorProgress -Writer $progress -Outcome $outcome -Message $message -ZipPath $script:lastZip
    Write-Host ''
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
}
exit $exitCode
