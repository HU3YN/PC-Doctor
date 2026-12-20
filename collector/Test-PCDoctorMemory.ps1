<#
.SYNOPSIS
    PC Doctor memory test: tests the RAM from inside Windows, or opens
    Windows' own memory test for the next restart.

.DESCRIPTION
    The test borrows most of the free memory (Windows and running programs
    keep 1 GB or 15% of the RAM, whichever is larger), writes patterns to it
    on every CPU thread and reads them back: solid zeros and ones,
    checkerboard and its inverse, walking ones and zeros, each word's own
    offset and its inverse, moving inversions, and a seeded random pattern
    checked on a second sweep. If another program needs memory while it
    runs, it gives some back.

    A test inside Windows cannot reach the memory Windows itself is using,
    so it can miss a fault there. A clean result is good evidence, not proof.
    Errors are strong evidence of a bad stick or slot, or of memory settings
    the PC cannot run (XMP/EXPO, an overclock).

    The result is a normal PC Doctor run (manifest.json with "memory_test",
    specs.json for the RAM modules) in a zip in the "runs" folder. It reads
    nothing else and sends nothing except that zip, and only when asked to.
    The memory it used is given back when it ends.

.PARAMETER Duration
    Quick (whole passes for at least 3 minutes), Standard (at least 15
    minutes and three passes) or UntilStopped (until Q, Esc or Ctrl+C).
    Without it, the script asks. One pass over all the patterns takes only
    seconds on a modern PC, which is too short to be good evidence.

.PARAMETER MinSeconds
    Run whole passes until at least this many seconds have run, instead of
    the duration's own time (3 or 15 minutes). 0 runs only the duration's
    passes. For a short test on a slow machine, or the automated tests.

.PARAMETER BootTest
    Open Windows Memory Diagnostic, which tests the RAM at the next restart,
    instead of testing from Windows.

.PARAMETER MaxMegabytes
    Test at most this much memory (for a quick look on a busy PC). Default:
    all that is free beyond the reserve.

.PARAMETER Label
    A note to recognise this run by. Never a customer's name.

.PARAMETER OutputDir
    Where run folders go. Default: a "runs" folder next to this script.

.PARAMETER UploadUrl
    Address of a PC Doctor server to send the result to.

.PARAMETER ResultLinkFile
    Set by MemoryTest.cmd when it asks for administrator rights: the file in
    this user's temp folder to hand the result link back through.

.PARAMETER NonInteractive
    Ask nothing (started by the PC Doctor window or a script).

.PARAMETER ProgressJson
    Set by the PC Doctor window: a file to write the test's progress to,
    about once a second (docs/run-format.md, "Progress file").

.PARAMETER StopFile
    Set by the PC Doctor window: the test stops, as if Q was pressed, once
    this file exists. The result so far is still saved.

.EXAMPLE
    .\Test-PCDoctorMemory.ps1 -Duration Quick
#>
[CmdletBinding()]
param(
    [ValidateSet('Quick', 'Standard', 'UntilStopped')]
    [string]$Duration,
    [ValidateRange(0, 86400)]
    [int]$MinSeconds = 0,
    [switch]$BootTest,
    [ValidateRange(0, 4194304)]
    [int]$MaxMegabytes = 0,
    [string]$Label = '',
    [string]$OutputDir = '',
    [string]$UploadUrl = '',
    [string]$ResultLinkFile = '',
    [switch]$NoZip,
    [switch]$NonInteractive,
    [string]$ProgressJson = '',
    [string]$StopFile = ''
)

$ErrorActionPreference = 'Continue'
# As administrator, modules load only from Windows' and Program Files'
# folders, as in Collect-PCDoctor.ps1 (review 2026-12-15).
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
Import-Module (Join-Path $scriptDir 'PCDoctorMemoryTest.psm1') -Force -DisableNameChecking
# For the PC Doctor window, which runs this with a hidden window.
$progress = New-PCDoctorProgressWriter -Path $ProgressJson -StopFile $StopFile -Kind 'memory'
trap {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ('The memory test stopped on an error: ' + $_.Exception.Message)
    break
}

$log = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
function Write-Step {
    param([string]$Text)
    $log.Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text))
    Write-Host "  $Text"
}

$interactive = (-not $NonInteractive) -and [Environment]::UserInteractive
$version = Get-PCDoctorCollectorVersion
$isAdmin = Test-PCDoctorAdmin
$userPath = $env:PATH
if ($isAdmin) {
    $safePath = Get-PCDoctorSafePath
    if ($safePath) { $env:PATH = $safePath }
}
function Exit-MemoryTest([int]$Code) {
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit $Code
}

Write-Host ''
Write-Host "PC Doctor memory test $version" -ForegroundColor Cyan
Write-Host 'It borrows free memory for the test and gives it back at the end. It changes nothing on this PC.'
Write-Host ''

if (-not $Duration -and -not $BootTest) {
    if ($interactive) {
        Write-Host '  1) Quick       about 3 minutes (whole passes of every pattern)'
        Write-Host '  2) Standard    about 15 minutes (at least three passes)'
        Write-Host '  3) Until I stop it (Q, Esc or Ctrl+C)'
        Write-Host '  4) Windows memory test at next restart (also tests the memory Windows uses)'
        $choice = (Read-PCDoctorAnswer -Prompt '  Choose 1, 2, 3 or 4 [1]').Trim()
        switch ($choice) {
            '2' { $Duration = 'Standard' }
            '3' { $Duration = 'UntilStopped' }
            '4' { $BootTest = $true }
            default { $Duration = 'Quick' }
        }
        Write-Host ''
    } else {
        $Duration = 'Quick'
    }
}

# ---- Windows Memory Diagnostic at the next restart -----------------------
if ($BootTest) {
    foreach ($line in (Get-PCDoctorMemoryDiagnosticText)) { Write-Host "  $line" }
    $mdsched = Get-PCDoctorMemoryDiagnosticPath
    if (-not (Test-Path -LiteralPath $mdsched -PathType Leaf)) {
        Write-Host '  Windows Memory Diagnostic (mdsched.exe) is not on this PC.' -ForegroundColor Yellow
        Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'Windows Memory Diagnostic is not on this PC.'
        Exit-MemoryTest 1
    }
    try {
        Start-Process -FilePath $mdsched -WorkingDirectory ([Environment]::SystemDirectory) -ErrorAction Stop
        Write-Host ''
        Write-Host '  Windows Memory Diagnostic is open. Choose one of its two buttons.' -ForegroundColor Green
    } catch {
        Write-Host "  Could not open Windows Memory Diagnostic: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message)" -ForegroundColor Yellow
        Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'Windows Memory Diagnostic could not be opened.'
        Exit-MemoryTest 1
    }
    Complete-PCDoctorProgress -Writer $progress -Outcome 'ok' -Message 'Windows Memory Diagnostic is open. It tests the memory at the next restart.'
    Exit-MemoryTest 0
}

$Label = Protect-PCDoctorText -Text $Label -MaxLength 200
if (-not $Label) { $Label = "Memory test ($($Duration.ToLowerInvariant() -replace 'untilstopped', 'until stopped'))" }

if (-not $UploadUrl -and $interactive) {
    $sendTo = Get-PCDoctorSendTo -Folder $scriptDir
    if ($sendTo) {
        $answer = Read-PCDoctorAnswer -Prompt "  Send the result to $sendTo when the test ends? It goes only there [Y/n]"
        if (-not $answer.Trim() -or $answer.Trim() -match '^(y|yes|j|ja|o|oui|s|si|sim)$') { $UploadUrl = $sendTo }
        else { Write-Host '  Not sent. The zip stays in the runs folder.' }
        Write-Host ''
    }
}

if (-not $OutputDir) { $OutputDir = Join-Path $scriptDir 'runs' }
$OutputDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
$started = Get-Date
$runName = 'PCDoctor-memtest-' + $started.ToString('yyyyMMdd-HHmmss')
$runDir = Join-Path $OutputDir $runName
try {
    New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "Cannot create the output folder $runDir : $($_.Exception.Message)" -ForegroundColor Red
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The folder for the result could not be created.'
    Exit-MemoryTest 1
}
# The PC Doctor window shows this line while the test runs. Not written
# through a link someone put there.
$progressFile = Join-Path $OutputDir 'memory-test-progress.txt'
function Write-ProgressFile([string]$Text) {
    try {
        $existing = Get-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
        if ($existing -and ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
        [System.IO.File]::WriteAllText($progressFile, $Text, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

$passesWanted = Get-PCDoctorMemoryTestPasses -Duration $Duration
Write-PCDoctorProgress -Writer $progress -Phase 'Reading PC specs' -Percent 0 -Live (ConvertTo-PCDoctorMemoryProgressLive -Passes $passesWanted) -Force
Write-Step 'Reading PC specs (for the RAM modules and their speeds) ...'
$specs = Get-PCDoctorSpecs
Write-PCDoctorJson -Object $specs -Path (Join-Path $runDir 'specs.json')
foreach ($module in @($specs.memory.modules)) {
    $speed = $(if ($module.configured_speed_mhz) { "$($module.configured_speed_mhz) MT/s" } else { 'speed unknown' })
    Write-Step ("  {0}: {1}, {2}, {3}" -f $module.slot, (Format-PCDoctorMemorySize -Bytes ([int64]$module.capacity_bytes)), $speed, $module.part_number)
}

Write-Step 'Preparing the test ...'
$compileError = $null
try { Initialize-PCDoctorMemoryTester } catch { $compileError = $_.Exception.Message }
$passes = Get-PCDoctorMemoryTestPasses -Duration $Duration
$leastSeconds = Get-PCDoctorMemoryTestMinSeconds -Duration $Duration
if ($PSBoundParameters.ContainsKey('MinSeconds') -and $passes -gt 0) { $leastSeconds = $MinSeconds }
$tester = $null
$plan = $null
if ($compileError) {
    $warnings.Add('The memory test could not be prepared: ' + $compileError)
    Write-Host "  ! The memory test could not be prepared: $(ConvertTo-PCDoctorPrintable -Text $compileError)" -ForegroundColor Red
} else {
    $plan = Get-PCDoctorMemoryTestPlan -TotalBytes ([PCDoctorMemory.Tester]::TotalPhysicalBytes()) `
        -AvailableBytes ([PCDoctorMemory.Tester]::AvailablePhysicalBytes()) -MaxBytes ([int64]$MaxMegabytes * 1MB) `
        -Is64BitProcess ([Environment]::Is64BitProcess)
    Write-Step ("RAM {0}, free {1}; kept free for Windows and programs: {2}; to test: {3}" -f (Format-PCDoctorMemorySize $plan.total_bytes),
        (Format-PCDoctorMemorySize $plan.available_bytes), (Format-PCDoctorMemorySize $plan.reserve_bytes), (Format-PCDoctorMemorySize $plan.test_bytes))
    if (-not [Environment]::Is64BitProcess) {
        $warnings.Add('This is a 32-bit PowerShell, which can test only 1 GB. Start the 64-bit one.')
        Write-Host '  ! 32-bit PowerShell: only 1 GB can be tested.' -ForegroundColor Yellow
    }
    if (-not $plan.enough) {
        $warnings.Add('Too little free memory to test. Close programs and try again.')
        Write-Host '  ! Too little free memory to test. Close programs and try again.' -ForegroundColor Yellow
    } else {
        $tester = New-Object PCDoctorMemory.Tester ([int64]$plan.chunk_bytes)
        $tester.TargetBytes = $plan.test_bytes
        $tester.ReserveBytes = $plan.reserve_bytes
        $tester.BackoffBelowBytes = $plan.backoff_below_bytes
        $tester.ReleaseUntilBytes = $plan.release_until_bytes
        $tester.Passes = $passes
        $tester.MinSeconds = [double]$leastSeconds
        $tester.Seed = [uint64]([long]$started.Ticks -band 0x7FFFFFFFFFFFFFFF)
    }
}

if ($tester) {
    Write-Host ''
    Write-Host '  Close other programs for the best coverage. The PC may feel slow while it runs.'
    Write-Host '  Press Q or Esc to stop early; the result so far is kept.' -ForegroundColor Cyan
    Write-Host ''
    $oldTreat = $null
    try { $oldTreat = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch { }
    $tester.Start()
    $lastFile = [datetime]::MinValue
    $stopAsked = $false
    try {
        while (-not $tester.Wait(500)) {
            if ((Test-PCDoctorMemoryStopKey) -or (-not $stopAsked -and (Test-PCDoctorStopRequested -Writer $progress))) {
                $stopAsked = $true
                $tester.RequestStop('stopped')
                Write-Host ''
                Write-Host '  Stopping: finishing the current step and giving the memory back ...'
            }
            $testPhase = [string]$tester.Phase
            if ($testPhase -eq 'testing') {
                $testPercent = [double]$tester.Percent
                $testElapsed = [double]$tester.ElapsedSeconds
                $progressLive = ConvertTo-PCDoctorMemoryProgressLive -Pass $tester.CurrentPass -Passes $passes -Pattern ([string]$tester.CurrentPattern) `
                    -GigabytesPerSecond $tester.GigabytesPerSecond -BytesTested $tester.BytesAllocated -Errors $tester.FaultsTotal
                $progressPhase = $(if ($stopAsked) { 'Stopping and giving the memory back' } else { 'Testing the memory' })
                Write-PCDoctorProgress -Writer $progress -Phase $progressPhase -Percent $testPercent `
                    -RemainingSeconds (Get-PCDoctorMemoryProgressRemaining -Percent $testPercent -ElapsedSeconds $testElapsed -Passes $passes) -Live $progressLive
            } else {
                $progressPhase = $(if ($testPhase -eq 'taking the memory') { 'Taking free memory for the test' } else { 'Giving the memory back' })
                $percentNow = $(if ($testPhase -eq 'taking the memory' -or $testPhase -eq 'not started') { 0 } else { [double]$tester.Percent })
                Write-PCDoctorProgress -Writer $progress -Phase $progressPhase -Percent $percentNow `
                    -Live (ConvertTo-PCDoctorMemoryProgressLive -Passes $passes -BytesTested $tester.BytesAllocated -Errors $tester.FaultsTotal)
            }
            if ($tester.Phase -eq 'testing') {
                $line = Format-PCDoctorMemoryTestProgress -Percent $tester.Percent -Pass $tester.CurrentPass -Passes $passes `
                    -Pattern $tester.CurrentPattern -GigabytesPerSecond $tester.GigabytesPerSecond -Errors $tester.FaultsTotal `
                    -MinSeconds $leastSeconds -ElapsedSeconds $tester.ElapsedSeconds
            } else {
                $line = "{0}: {1} of {2}" -f $tester.Phase, (Format-PCDoctorMemorySize $tester.BytesAllocated), (Format-PCDoctorMemorySize $plan.test_bytes)
            }
            $width = 79
            try { $width = [math]::Max(40, [Console]::WindowWidth - 1) } catch { }
            if ($line.Length -gt $width) { $line = $line.Substring(0, $width) }
            Write-Host ("`r" + $line.PadRight($width)) -NoNewline -ForegroundColor $(if ($tester.FaultsTotal -gt 0) { 'Yellow' } else { 'Gray' })
            if (((Get-Date) - $lastFile).TotalSeconds -ge 2) { Write-ProgressFile $line; $lastFile = Get-Date }
        }
    } finally {
        # Ctrl+C before the key setting took effect, or the window closing:
        # the test's threads are background threads and end with the process,
        # and Windows takes the memory back.
        if (-not $tester.IsFinished) { $tester.RequestStop('stopped'); [void]$tester.Wait(30000) }
        if ($null -ne $oldTreat) { try { [Console]::TreatControlCAsInput = $oldTreat } catch { } }
        Remove-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
    }
    Write-Host ''
    if ($tester.ErrorText) {
        $warnings.Add('The memory test stopped on an error: ' + $tester.ErrorText)
        $log.Add('Memory test error: ' + $tester.ErrorText)
    }
}

# ---- the result ----------------------------------------------------------
$record = $null
if ($tester) {
    $record = ConvertTo-PCDoctorMemoryTestRecord -Duration $Duration -PassesPlanned $passes -MinSeconds $leastSeconds -Plan $plan -Result $tester `
        -PatternNames ([PCDoctorMemory.Tester]::PatternNames)
    if ([int64]$record.bytes_tested -gt 0 -and -not $record.pages_locked) {
        $log.Add('Windows did not let the test lock all of its memory in RAM; some of it may have been moved to the page file while it ran.')
    }
    Write-Host ''
    $colour = $(if ([int64]$record.errors_total -gt 0) { 'Red' } elseif ([int]$record.passes_completed -ge 1 -and [int64]$record.bytes_tested -ge 256MB) { 'Green' } else { 'Yellow' })
    foreach ($line in (Format-PCDoctorMemoryTestVerdict -Record $record)) { Write-Host "  $line" -ForegroundColor $colour; $log.Add($line) }
    # Invariant culture: -f would write "9,8 GB/s" on a German or French PC.
    if ($record.speed_gb_per_s) { Write-Step ([string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} GB/s over {1} s on {2} threads.', $record.speed_gb_per_s, $record.duration_seconds, $record.threads)) }
}

$finished = Get-Date
$manifest = [ordered]@{
    schema_version = Get-PCDoctorSchemaVersion
    run_id         = [guid]::NewGuid().ToString()
    collector      = [ordered]@{ name = 'pcdoctor-collector-ps'; version = $version; powershell = $PSVersionTable.PSVersion.ToString() }
    started_at     = ConvertTo-PCDoctorIsoTime $started
    finished_at    = ConvertTo-PCDoctorIsoTime $finished
    mode           = 'memory_test'
    label          = $Label
    capture        = $null
    is_admin       = $isAdmin
    memory_test    = $record
    warnings       = @($warnings | ForEach-Object { Protect-PCDoctorText -Text $_ -MaxLength 600 })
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
        Write-Host "  Could not create the zip: $($_.Exception.Message)" -ForegroundColor Yellow
        $zipPath = $null
    }
}
Write-Host ''
Write-Host "  Run folder: $runDir"
if ($zipPath) { Write-Host "  Zip file:   $zipPath" -ForegroundColor Green }

$uploadFailed = $false
if ($UploadUrl -and $zipPath) {
    Write-Host "  Uploading to $UploadUrl ..."
    try {
        $answer = Send-PCDoctorRun -ZipPath $zipPath -Url $UploadUrl -Label $Label
        $link = Get-PCDoctorResultLink -BaseUrl $UploadUrl -Answer $answer
        if (-not $link) {
            Write-Host '  Uploaded, but the server did not send back a usable link. Open the dashboard to see the run.' -ForegroundColor Yellow
        } elseif ($isAdmin -and $ResultLinkFile -and (Write-PCDoctorResultLink -Path $ResultLinkFile -Link $link)) {
            Write-Host "  Uploaded: $link" -ForegroundColor Green
            Write-Host '  It opens in your browser now.'
        } elseif ($isAdmin) {
            # Never start a browser from an administrator process.
            Write-Host "  Uploaded: $link" -ForegroundColor Green
            Write-Host '  Open it in your browser (it is not opened from here, because this window runs as administrator).'
        } else {
            Write-Host "  Uploaded: $link" -ForegroundColor Green
            if ($interactive -and $answer.share_key) { Start-Process ($link + '?sent=1') }
        }
    } catch {
        $uploadFailed = $true
        Write-Host "  Upload failed: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message)" -ForegroundColor Red
        Write-Host '  The zip is still on disk - drop it on the dashboard instead.'
    }
} elseif ($zipPath -and -not $NonInteractive) {
    Write-Host '  Next: drop this zip on the Runs page of the dashboard.'
}
Write-Host ''
# The last progress write, for the PC Doctor window.
if (-not $tester) {
    $why = $(if ($compileError) { 'The memory test could not be prepared.' } else { 'Too little free memory to test. Close programs and try again.' })
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message $why -ZipPath $zipPath
} else {
    $finalLive = ConvertTo-PCDoctorMemoryProgressLive -Pass ([int]$record.passes_completed - 1) -Passes $passes -GigabytesPerSecond $record.speed_gb_per_s `
        -BytesTested $record.bytes_tested -Errors $record.errors_total
    if ([int]$record.passes_completed -lt 1) { $finalLive.pass = $null }
    if ($tester.ErrorText) {
        Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The memory test stopped on an error. The result so far is saved.' -ZipPath $zipPath -Live $finalLive
    } else {
        $outcome = $(if ([string]$tester.StopReason -eq 'stopped') { 'stopped' } else { 'ok' })
        $errorCount = [int64]$record.errors_total
        $done = $(if ($errorCount -gt 0) { "$errorCount memory error(s) found: a bad stick or slot, or memory settings this PC cannot run." } else { 'No memory errors found.' })
        if ($outcome -eq 'stopped') { $done = 'Stopped before the end, as asked. ' + $done }
        if ($uploadFailed) { $done += ' The upload failed; the zip is still on this PC.' }
        Complete-PCDoctorProgress -Writer $progress -Outcome $outcome -Message $done -ZipPath $zipPath -Live $finalLive
    }
}
if ($uploadFailed) { Exit-MemoryTest 2 }
if (-not $tester) { Exit-MemoryTest 1 }
Exit-MemoryTest 0
