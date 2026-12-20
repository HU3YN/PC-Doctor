<#
.SYNOPSIS
    PC Doctor disk test: measures how fast one drive reads and writes, and
    gathers that drive's health in the same run.

.DESCRIPTION
    The test creates one new folder at the root of the chosen drive with one
    new test file in it (1 GB by default), writes the file once, then times
    six tests on it, each for a fixed time: sequential read and write in
    1 MiB blocks, random 4 KiB reads and writes with one request at a time
    (QD1), and random 4 KiB reads and writes with 32 at a time (QD32, one
    thread each). Every read and write bypasses Windows' file cache, so the
    drive itself is measured. Each test reports MB/s, IOPS and latency
    (median and 99th percentile). Every 4 KiB block of the file carries a tag,
    and every read checks it, so a drive that returns the wrong data is
    caught.

    It never opens a file it did not create. The test file is deleted when
    the test ends, on every path: Windows deletes it itself when the test
    closes it, even if this window is closed or the PC Doctor process is
    killed. The empty folder is removed at the end (or by the next disk test,
    if the window was closed).

    The drive needs free space of at least three times the test file plus
    5 GB; otherwise only the health is gathered.

    The result is a normal PC Doctor run (manifest.json with "disk_test",
    specs.json, disks.json) in a zip in the "runs" folder. It reads nothing
    else and sends nothing except that zip, and only when asked to.

.PARAMETER Drive
    The drive letter to test (C, C: or C:\). Without it, the script asks;
    with -NonInteractive it tests the Windows drive.

.PARAMETER SizeMB
    Size of the test file in MiB (64 to 65536). Default 1024.

.PARAMETER Seconds
    How long each of the six tests runs (2 to 120). Default 10.

.PARAMETER NoQueueDepth32
    Leave out the two QD32 tests.

.PARAMETER Label
    A note to recognise this run by. Never a customer's name.

.PARAMETER OutputDir
    Where run folders go. Default: a "runs" folder next to this script.

.PARAMETER UploadUrl
    Address of a PC Doctor server to send the result to.

.PARAMETER ResultLinkFile
    Set by DiskTest.cmd when it asks for administrator rights: the file in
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
    .\Test-PCDoctorDisk.ps1 -Drive D -SizeMB 2048
#>
[CmdletBinding()]
param(
    [string]$Drive = '',
    [ValidateRange(64, 65536)]
    [int]$SizeMB = 1024,
    [ValidateRange(2, 120)]
    [int]$Seconds = 10,
    [switch]$NoQueueDepth32,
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
Import-Module (Join-Path $scriptDir 'PCDoctorDiskTest.psm1') -Force -DisableNameChecking
# For the PC Doctor window, which runs this with a hidden window.
$progress = New-PCDoctorProgressWriter -Path $ProgressJson -StopFile $StopFile -Kind 'disk'
trap {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ('The disk test stopped on an error: ' + $_.Exception.Message)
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
function Exit-DiskTest([int]$Code, [string]$Problem = '') {
    # A problem that ends the test before it ran goes to the progress file.
    if ($Problem) { Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message $Problem }
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit $Code
}

Write-Host ''
Write-Host "PC Doctor disk test $version" -ForegroundColor Cyan
Write-Host 'It writes one test file of its own to the drive, times reads and writes on it, and deletes it. Your files are never opened.'
Write-Host ''

$systemLetter = 'C'
if ($env:SystemDrive) { $systemLetter = ConvertTo-PCDoctorDiskTestLetter -Drive $env:SystemDrive }
if (-not $Drive) {
    if ($interactive) {
        foreach ($info in @([System.IO.DriveInfo]::GetDrives())) {
            try {
                if (-not $info.IsReady) { continue }
                $type = [string]$info.DriveType
                if ($type -ne 'Fixed' -and $type -ne 'Removable') { continue }
                Write-Host ('  {0}  {1,-10} {2} free of {3}' -f $info.Name.Substring(0, 2), $type,
                    (Format-PCDoctorDiskTestSize -Bytes $info.AvailableFreeSpace), (Format-PCDoctorDiskTestSize -Bytes $info.TotalSize))
            } catch { }
        }
        $answer = (Read-PCDoctorAnswer -Prompt "  Drive to test [$systemLetter]").Trim()
        $Drive = $(if ($answer) { $answer } else { $systemLetter })
        Write-Host ''
    } else {
        $Drive = $systemLetter
    }
}
$letter = ConvertTo-PCDoctorDiskTestLetter -Drive $Drive
if (-not $letter) {
    Write-Host "  '$(ConvertTo-PCDoctorPrintable -Text $Drive -MaxLength 20)' is not a drive letter. Give one such as C or D:." -ForegroundColor Red
    Exit-DiskTest 1 'That is not a drive letter.'
}
$root = $letter + ':\'
$fileBytes = [int64]$SizeMB * 1MB

$Label = Protect-PCDoctorText -Text $Label -MaxLength 200
if (-not $Label) { $Label = "Disk test ($($letter):)" }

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
$runName = 'PCDoctor-disktest-' + $started.ToString('yyyyMMdd-HHmmss')
$runDir = Join-Path $OutputDir $runName
try {
    New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "Cannot create the output folder $runDir : $($_.Exception.Message)" -ForegroundColor Red
    Exit-DiskTest 1 'The folder for the result could not be created.'
}
# The PC Doctor window shows this line while the test runs. Not written
# through a link someone put there.
$progressFile = Join-Path $OutputDir 'disk-test-progress.txt'
function Write-ProgressFile([string]$Text) {
    try {
        $existing = Get-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
        if ($existing -and ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
        [System.IO.File]::WriteAllText($progressFile, $Text, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

# ---- the drive and its health ---------------------------------------------
Write-PCDoctorProgress -Writer $progress -Phase 'Reading PC specs and disk health' -Percent 0 -Live (ConvertTo-PCDoctorDiskProgressLive) -Force
Write-Step 'Reading PC specs ...'
$specs = Get-PCDoctorSpecs
Write-PCDoctorJson -Object $specs -Path (Join-Path $runDir 'specs.json')
Write-Step 'Reading disk health ...'
$disks = Get-PCDoctorDisks
Write-PCDoctorJson -Object $disks -Path (Join-Path $runDir 'disks.json')
foreach ($line in @($disks.warnings)) { if ($line) { $warnings.Add([string]$line) } }
$selected = Select-PCDoctorDiskTestDisk -Disks $disks -Letter $letter
if ($selected.disk) {
    $d = $selected.disk
    Write-Step ("{0}: is on {1} ({2}, {3}), health: {4}" -f $letter, $d.name, $d.media_type, $d.bus_type, $d.health_status)
    $r = $d.reliability
    if ($r) {
        $parts = @()
        if ($null -ne $r.temperature_c) { $parts += "temperature $($r.temperature_c) C" }
        if ($null -ne $r.wear_pct) { $parts += "wear $($r.wear_pct)%" }
        if ($null -ne $r.power_on_hours) { $parts += "$($r.power_on_hours) hours powered on" }
        if ($null -ne $r.read_errors_uncorrected) { $parts += "$($r.read_errors_uncorrected) uncorrected read errors" }
        if ($null -ne $r.write_errors_uncorrected) { $parts += "$($r.write_errors_uncorrected) uncorrected write errors" }
        if ($parts.Count -gt 0) { Write-Step ('  ' + ($parts -join ', ')) }
    } else {
        Write-Step '  Windows did not give this drive''s wear, temperature and error counters.'
    }
} else {
    Write-Step "Could not tell which physical disk holds $($letter): (a USB stick, Storage Spaces or a RAID volume); its speed is not judged against a kind of drive."
}

# ---- can it be tested? ----------------------------------------------------
$refusal = $null
$freeBefore = [int64]0
try {
    $info = New-Object System.IO.DriveInfo($root)
    if (-not $info.IsReady) {
        $refusal = "Drive $($letter): is not ready (no disk in it, or it is not there)."
    } else {
        $why = Test-PCDoctorDiskTestDriveType -DriveType ([string]$info.DriveType) -FileSystem ([string]$info.DriveFormat)
        if ($why) { $refusal = "Drive $($letter): cannot be tested. $why" }
        $freeBefore = [int64]$info.AvailableFreeSpace
    }
} catch {
    $refusal = "Drive $($letter): cannot be read: $($_.Exception.Message)"
}
if (-not $refusal) {
    $space = Get-PCDoctorDiskTestSpace -FreeBytes $freeBefore -FileBytes $fileBytes
    Write-Step ("Free on {0}: {1}; test file {2}; needed free: {3}" -f $letter, (Format-PCDoctorDiskTestSize $space.free_bytes),
        (Format-PCDoctorDiskTestSize $space.file_bytes), (Format-PCDoctorDiskTestSize $space.needed_bytes))
    if (-not $space.enough) {
        $refusal = "Too little free space on $($letter): for the speed test (it needs three times the test file plus 5 GB free). Only the health was read. Try a smaller -SizeMB or free some space."
    }
}

$tester = $null
$planned = @((Get-PCDoctorDiskTestList -NoQueueDepth32:$NoQueueDepth32) | ForEach-Object { [string]$_.name })
if ($refusal) {
    $warnings.Add($refusal)
    Write-Host "  ! $refusal" -ForegroundColor Yellow
} else {
    $leftovers = Remove-PCDoctorDiskTestLeftovers -Root $root
    if ($leftovers -gt 0) { Write-Step "Removed $leftovers empty folder(s) an earlier disk test left on $($letter):." }
    Write-Step 'Preparing the test ...'
    $compileError = $null
    try { Initialize-PCDoctorDiskTester } catch { $compileError = $_.Exception.Message }
    if ($compileError) {
        $warnings.Add('The disk test could not be prepared: ' + $compileError)
        Write-Host "  ! The disk test could not be prepared: $(ConvertTo-PCDoctorPrintable -Text $compileError)" -ForegroundColor Red
    } else {
        $tester = New-Object PCDoctorDisk.Tester
        $tester.Folder = Get-PCDoctorDiskTestFolder -Letter $letter
        $tester.FileBytes = $fileBytes
        $tester.SecondsPerTest = [double]$Seconds
        $tester.QueueDepth32 = (-not $NoQueueDepth32)
        $tester.Seed = [uint64](([long]$started.Ticks -band 0x7FFFFFFFFFFFFFFF) -bor 1)
    }
}

$labels = @{}
foreach ($test in (Get-PCDoctorDiskTestList)) { $labels[[string]$test.name] = [string]$test.label }
# BitLocker encrypting or decrypting the drive rewrites all of it in the
# background, which makes a working drive look slow (a real laptop,
# 2026-12-18). Read before and after the test, so the diagnosis can say so.
$bitLockerStart = $null
$bitLockerEnd = $null
$busy = $null
if ($tester) {
    $bitLockerStart = Select-PCDoctorDiskTestBitLocker -BitLocker (Get-PCDoctorBitLocker) -Letter $letter
    $busy = Format-PCDoctorDiskTestBitLocker -State $bitLockerStart -Letter $letter
    if ($busy) {
        $warnings.Add($busy)
        $log.Add($busy)
        Write-Host ''
        Write-Host "  ! $busy" -ForegroundColor Yellow
    }
}
if ($tester) {
    Write-Host ''
    Write-Host '  Close other programs for a fair result. Press Q or Esc to stop early; the result so far is kept.' -ForegroundColor Cyan
    Write-Host ''
    $oldTreat = $null
    try { $oldTreat = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch { }
    $lastFile = [datetime]::MinValue
    $stopAsked = $false
    try {
        $tester.Start()
        while (-not $tester.Wait(500)) {
            if ((Test-PCDoctorDiskStopKey) -or (-not $stopAsked -and (Test-PCDoctorStopRequested -Writer $progress))) {
                $stopAsked = $true
                $tester.RequestStop('stopped')
                Write-Host ''
                Write-Host '  Stopping: finishing the current step and deleting the test file ...'
            }
            $testPhase = [string]$tester.Phase
            $testPercent = [double]$tester.Percent
            $testLabel = $labels[[string]$tester.CurrentTest]
            $progressPhase = $(if ($stopAsked) { 'Stopping and deleting the test file' } elseif ($testPhase -eq 'preparing' -or $testPhase -eq 'creating') { 'Writing the test file' } elseif ($testPhase -eq 'testing' -and $testLabel) { $testLabel } else { 'Cleaning up' })
            Write-PCDoctorProgress -Writer $progress -Phase $progressPhase -Percent $testPercent `
                -RemainingSeconds (Get-PCDoctorDiskProgressRemaining -Percent $testPercent -Phase $testPhase -Tests $planned.Count -SecondsPerTest $Seconds) `
                -Live (ConvertTo-PCDoctorDiskProgressLive -Phase $testPhase -CurrentTest ([string]$tester.CurrentTest) -MegabytesPerSecond $tester.CurrentMegabytesPerSecond -Errors $tester.VerifyErrors)
            $line = Format-PCDoctorDiskTestProgress -Percent $tester.Percent -Phase $tester.Phase `
                -Label $labels[[string]$tester.CurrentTest] -MegabytesPerSecond $tester.CurrentMegabytesPerSecond
            $width = 79
            try { $width = [math]::Max(40, [Console]::WindowWidth - 1) } catch { }
            if ($line.Length -gt $width) { $line = $line.Substring(0, $width) }
            Write-Host ("`r" + $line.PadRight($width)) -NoNewline
            if (((Get-Date) - $lastFile).TotalSeconds -ge 2) { Write-ProgressFile $line; $lastFile = Get-Date }
        }
    } finally {
        # Ctrl+C before the key setting took effect: stop the test and let it
        # delete its file. If the window closes, Windows deletes the file
        # itself when the process ends (the file was opened delete-on-close).
        if (-not $tester.IsFinished) { $tester.RequestStop('stopped'); [void]$tester.Wait(60000) }
        if ($null -ne $oldTreat) { try { [Console]::TreatControlCAsInput = $oldTreat } catch { } }
        Remove-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
    }
    Write-Host ''
    $bitLockerEnd = Select-PCDoctorDiskTestBitLocker -BitLocker (Get-PCDoctorBitLocker) -Letter $letter
    $busyEnd = Format-PCDoctorDiskTestBitLocker -State $bitLockerEnd -Letter $letter
    if ($busyEnd -and -not $busy) {
        $warnings.Add($busyEnd)
        $log.Add($busyEnd)
        Write-Host "  ! $busyEnd" -ForegroundColor Yellow
    }
    if ($tester.ErrorText) {
        $warnings.Add('The disk test stopped on an error: ' + $tester.ErrorText)
        $log.Add('Disk test error (' + [string]$tester.ErrorTest + '): ' + $tester.ErrorText)
    }
}

# ---- the result ------------------------------------------------------------
$record = $null
if ($tester) {
    $record = ConvertTo-PCDoctorDiskTestRecord -Letter $letter -FileBytes $fileBytes -SecondsPerTest ([double]$Seconds) `
        -Planned $planned -Tester $tester -Selected $selected -FreeBytesBefore $freeBefore `
        -BitLockerStart $bitLockerStart -BitLockerEnd $bitLockerEnd
    Write-Host ''
    if ($record.prepare_mb_per_s) { Write-Step ("Writing the {0} test file took {1} s ({2} MB/s)." -f (Format-PCDoctorDiskTestSize $fileBytes), $record.prepare_seconds, $record.prepare_mb_per_s) }
    foreach ($line in (Format-PCDoctorDiskTestTable -Record $record)) { Write-Host "  $line"; $log.Add($line) }
    Write-Host ''
    $bad = ([int64]$record.verify_errors -gt 0 -or $null -ne $record.io_error)
    foreach ($line in (Format-PCDoctorDiskTestVerdict -Record $record)) {
        Write-Host "  $line" -ForegroundColor $(if ($bad) { 'Red' } else { 'Green' })
        $log.Add($line)
    }
    if (-not $record.cleaned_up) { $warnings.Add('The disk test folder could not be removed: ' + [string]$tester.Folder) }
}

$finished = Get-Date
$manifest = [ordered]@{
    schema_version = Get-PCDoctorSchemaVersion
    run_id         = [guid]::NewGuid().ToString()
    collector      = [ordered]@{ name = 'pcdoctor-collector-ps'; version = $version; powershell = $PSVersionTable.PSVersion.ToString() }
    started_at     = ConvertTo-PCDoctorIsoTime $started
    finished_at    = ConvertTo-PCDoctorIsoTime $finished
    mode           = 'disk_test'
    label          = $Label
    capture        = $null
    is_admin       = $isAdmin
    disk_test      = $record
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
$progressLive = ConvertTo-PCDoctorDiskProgressLive
if ($tester) { $progressLive.errors = [int64]$tester.VerifyErrors }
if (-not $tester) {
    $why = $(if ($refusal) { $refusal } else { 'The disk test could not be prepared.' })
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ($why + ' The drive''s health is in the result.') -ZipPath $zipPath -Live $progressLive
} elseif ($tester.ErrorText) {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The disk test stopped on a read or write error. The result so far is saved.' -ZipPath $zipPath -Live $progressLive
} elseif ([string]$tester.StopReason -eq 'stopped') {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'stopped' -Message 'Stopped before the end, as asked. The result so far is saved.' -ZipPath $zipPath -Live $progressLive
} else {
    $done = $(if ([int64]$tester.VerifyErrors -gt 0) { "Finished with $([int64]$tester.VerifyErrors) data error(s): back up this drive now." } else { 'Finished. No read or write errors.' })
    if ($uploadFailed) { $done += ' The upload failed; the zip is still on this PC.' }
    Complete-PCDoctorProgress -Writer $progress -Outcome 'ok' -Message $done -ZipPath $zipPath -Live $progressLive
}
if ($uploadFailed) { Exit-DiskTest 2 }
if (-not $tester) { Exit-DiskTest 1 }
Exit-DiskTest 0
