<#
.SYNOPSIS
    Runs the real collector on this PC and checks what it wrote.

.DESCRIPTION
    Used by CI on a Windows runner, and handy after changing the collector:
        .\collector\tests\Invoke-IntegrationTest.ps1 -Mode Quick
        .\collector\tests\Invoke-IntegrationTest.ps1 -Mode Capture -Seconds 8
    It fails (exit 1) if a file is missing or malformed, or if the computer name
    or the user name appears anywhere in the output.
#>
[CmdletBinding()]
param(
    [ValidateSet('Quick', 'Capture')]
    [string]$Mode = 'Quick',
    [int]$Seconds = 8,
    [string]$OutputDir = (Join-Path ([System.IO.Path]::GetTempPath()) ('pcdoctor-it-' + [guid]::NewGuid().ToString('N').Substring(0, 8))),
    # Which PowerShell runs the collector: 'powershell' (5.1) or 'pwsh' (7).
    [string]$Shell = 'powershell',
    # A capture that installs the temperature driver itself, reads through it,
    # and must leave nothing of it behind (needs the files fetch-tools puts in
    # collector/tools).
    [switch]$TemperatureDriver
)

$ErrorActionPreference = 'Stop'
$collector = Join-Path (Split-Path -Parent $PSScriptRoot) 'Collect-PCDoctor.ps1'
$failures = New-Object System.Collections.Generic.List[string]
function Assert-That([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host "  ok    $Message" } else { Write-Host "  FAIL  $Message" -ForegroundColor Red; $failures.Add($Message) }
}

Write-Host "Running the collector: $Shell, mode $Mode"
$arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $collector, '-Mode', $Mode, '-OutputDir', $OutputDir,
    '-Label', 'integration test', '-NonInteractive')
if ($Mode -eq 'Capture') { $arguments += @('-Seconds', [string]$Seconds) }
if ($TemperatureDriver) { $arguments += '-InstallTemperatureDriver' }
# A quick run also takes every error and warning (events_all.json) and saves
# the .evtx logs next to the run, so the scrub is checked on real event text.
if ($Mode -eq 'Quick') { $arguments += @('-AllEvents', '-ExportEventLogs') }
$watch = [System.Diagnostics.Stopwatch]::StartNew()
& $Shell @arguments
$exitCode = $LASTEXITCODE
Write-Host ("Collector finished in {0:0.0} s with exit code {1}" -f $watch.Elapsed.TotalSeconds, $exitCode)
Assert-That ($exitCode -eq 0) 'collector exits with code 0'

$runDir = @(Get-ChildItem -LiteralPath $OutputDir -Directory -Filter 'PCDoctor-run-*')[0]
$zip = @(Get-ChildItem -LiteralPath $OutputDir -Filter 'PCDoctor-run-*.zip')[0]
Assert-That ($null -ne $runDir) 'a run folder was created'
Assert-That ($null -ne $zip -and $zip.Length -gt 0) 'a zip was created'
if (-not $runDir) { exit 1 }

$expected = @('manifest.json', 'specs.json', 'events.json', 'disks.json', 'collector.log')
if ($Mode -eq 'Capture') { $expected += 'sensors.csv' }
foreach ($name in $expected) { Assert-That (Test-Path (Join-Path $runDir.FullName $name)) "$name exists" }

$allowed = @('manifest.json', 'specs.json', 'events.json', 'disks.json', 'collector.log', 'sensors.csv',
    'sensors_raw.json', 'presentmon.csv', 'events_all.json')
foreach ($file in Get-ChildItem -LiteralPath $runDir.FullName -File) {
    Assert-That ($allowed -contains $file.Name) "$($file.Name) is a known run file"
}

function Read-Json([string]$Name) {
    $path = Join-Path $runDir.FullName $Name
    $bytes = [System.IO.File]::ReadAllBytes($path)
    Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) "$Name has no byte-order mark"
    return ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)
}

$manifest = Read-Json 'manifest.json'
Assert-That ($manifest.schema_version -eq 1) 'manifest: schema_version is 1'
Assert-That ($manifest.mode -eq $Mode.ToLowerInvariant()) "manifest: mode is $($Mode.ToLowerInvariant())"
# Checked on the file's text: PowerShell 7 turns date strings into date objects when reading JSON.
$manifestText = [System.IO.File]::ReadAllText((Join-Path $runDir.FullName 'manifest.json'))
Assert-That ($manifestText -match '"started_at":\s*"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"') 'manifest: started_at is ISO UTC'
Assert-That ($manifest.label -eq 'integration test') 'manifest: label is kept'
Assert-That ($manifest.collector.version -match '^\d+\.\d+\.\d+$') 'manifest: collector version'
Write-Host "  manifest warnings: $(@($manifest.warnings) -join ' | ')"

$specs = Read-Json 'specs.json'
Assert-That (@($specs.cpu).Count -ge 1 -and $specs.cpu[0].name) 'specs: a CPU with a name'
Assert-That ($specs.memory.total_bytes -gt 0) 'specs: memory total'
Assert-That ($specs.memory.modules -is [array]) 'specs: memory modules is a list'
Assert-That ($specs.gpu -is [array]) 'specs: gpu is a list'
Assert-That ($specs.power_plan_guid -match '^[0-9a-f-]{36}$') 'specs: power plan GUID'
Assert-That ($specs.os.caption -and $specs.os.build) 'specs: Windows caption and build'
Assert-That ($specs.safety -and $specs.safety.system_drive.free_bytes -gt 0) 'specs: safety facts with free space on the Windows drive'
Assert-That ($specs.safety.elevated -is [bool]) 'specs: safety says whether it ran as administrator'
Assert-That ($null -ne $specs.startup -and $null -ne $specs.startup.processes) 'specs: startup programs and the busiest programs were read'
Assert-That (@($specs.startup.processes.top).Count -ge 1) 'specs: at least one busy program is listed'
$startupText = ConvertTo-Json -InputObject $specs.startup -Depth 8
Assert-That ($startupText -notmatch '(?i)[a-z]:\\\\') 'specs: the startup list holds no folder path'
Write-Host "  startup items: $(@($specs.startup.items).Count) of $($specs.startup.items_total); error: $($specs.startup.error)"

$events = Read-Json 'events.json'
Assert-That ($events.window_days -eq 30) 'events: window_days'
Assert-That ($events.events -is [array]) 'events: events is a list'
Write-Host "  events collected: $(@($events.events).Count); reader notes: $(@($events.errors) -join ' | ')"
foreach ($item in @($events.events | Select-Object -First 3)) {
    Write-Host ("    {0} {1} #{2} [{3}]" -f $item.time, $item.provider, $item.id, $item.level)
}

$disks = Read-Json 'disks.json'
Assert-That (@($disks.physical_disks).Count -ge 1) 'disks: at least one physical disk'
Assert-That (@($disks.volumes | Where-Object { $_.is_system }).Count -eq 1) 'disks: exactly one system volume'
Assert-That ($disks.physical_disks[0].health_status -match '^(Healthy|Warning|Unhealthy|Unknown)$') 'disks: health status is a word'

if ($Mode -eq 'Capture') {
    $rows = @(Get-Content -LiteralPath (Join-Path $runDir.FullName 'sensors.csv'))
    Assert-That ($rows[0] -match '^elapsed_s,cpu_temp_c,cpu_load_pct,') 'sensors.csv: header'
    Assert-That ($rows.Count -ge 3) "sensors.csv: has samples ($($rows.Count - 1))"
    $columns = $rows[0].Split(',')
    $last = $rows[-1].Split(',')
    Assert-That ($columns[-1] -eq 'game_foreground') 'sensors.csv: the last column is game_foreground'
    $shortRows = @($rows | Select-Object -Skip 1 | Where-Object { $_.Split(',').Count -ne $columns.Count })
    Assert-That ($last.Count -eq $columns.Count -and $shortRows.Count -eq 0) 'sensors.csv: every row has every column'
    $foregroundCells = @($rows | Select-Object -Skip 1 | ForEach-Object { $_.Split(',')[-1] })
    Assert-That (@($foregroundCells | Where-Object { $_ -notmatch '^[01]?$' }).Count -eq 0) 'sensors.csv: game_foreground is 1, 0 or empty'
    $foreground = $manifest.capture.foreground
    Assert-That ($null -ne $foreground -and $foreground.samples_known -eq @($foregroundCells | Where-Object { $_ -ne '' }).Count -and $foreground.samples_game_foreground -eq @($foregroundCells | Where-Object { $_ -eq '1' }).Count) "manifest: capture.foreground matches the file ($($foreground | ConvertTo-Json -Compress))"
    $cpuLoad = $last[[array]::IndexOf($columns, 'cpu_load_pct')]
    $ram = $last[[array]::IndexOf($columns, 'ram_used_pct')]
    Assert-That ($cpuLoad -match '^\d+(\.\d+)?$') "sensors.csv: CPU load is a number ($cpuLoad)"
    Assert-That ($ram -match '^\d+(\.\d+)?$') "sensors.csv: RAM use is a number ($ram)"
    Write-Host "  sensor source: $($manifest.capture.sensors.source); samples: $($manifest.capture.sensors.samples) in $($manifest.capture.actual_seconds) s"
    Write-Host "  presentmon: used=$($manifest.capture.presentmon.used) exit=$($manifest.capture.presentmon.exit_code) frames=$($manifest.capture.presentmon.frames)"
    Write-Host "  last row: $($rows[-1])"
    $overhead = $manifest.capture.overhead
    $overheadCpu = $null
    if ($overhead -and $overhead.collector) { $overheadCpu = $overhead.collector.cpu_seconds }
    Assert-That (($null -ne $overheadCpu) -and ($overheadCpu -is [ValueType]) -and ([double]$overheadCpu -ge 0)) "manifest: capture.overhead.collector.cpu_seconds is a number >= 0 ($overheadCpu)"
    if ($overhead) { Write-Host "  overhead: PC Doctor itself used about $($overhead.total_avg_total_pct)% of the CPU during the capture ($($overhead.logical_processors) logical processors)" }
    Assert-That ($manifest.capture.sensors.samples -eq ($rows.Count - 1)) 'manifest: sample count matches the file'
    Assert-That (-not (Test-Path (Join-Path $runDir.FullName 'presentmon_raw.csv'))) 'the unfiltered PresentMon file is gone'
    if ($TemperatureDriver) {
        $driver = $manifest.capture.temperature_driver
        Write-Host "  temperature driver: $($driver | ConvertTo-Json -Compress)"
        Assert-That ($driver.installed_by_collector -eq $true) 'temperature driver: installed by the collector'
        Write-Host "  temperature files fetched by the collector: $($driver.files_fetched)"
        Assert-That ($driver.removed -eq $true) 'temperature driver: removed after the capture'
        Assert-That ($manifest.capture.sensors.source -eq 'librehardwaremonitorlib') "temperature driver: sensors came through it ($($manifest.capture.sensors.source))"
        # LibreHardwareMonitor has no "CPU speed against rated" sensor; it comes
        # from Windows' counter in the same second (empty in every driver
        # capture before 2026-12-01, found on the owner's PC).
        $perf = $last[[array]::IndexOf($columns, 'cpu_perf_pct')]
        Assert-That ($perf -match '^\d+(\.\d+)?$') "temperature driver: CPU speed against rated is filled from Windows ($perf)"
        Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'PCDoctorCollector.psm1') -Force -DisableNameChecking
        $left = Get-PCDoctorPawnIOLeftovers
        Write-Host "  leftovers: $($left | ConvertTo-Json -Compress)"
        Assert-That ($left.clean) 'temperature driver: nothing of PawnIO is left on the PC'
        Assert-That (-not (Test-PCDoctorPawnIOMarker)) 'temperature driver: the marker in HKLM\SOFTWARE\PCDoctor is gone'
        $leftFolders = @(Get-ChildItem -LiteralPath (Join-Path $env:SystemRoot 'Temp') -Directory -Filter 'pcdoctor-*' -ErrorAction SilentlyContinue)
        Assert-That ($leftFolders.Count -eq 0) "temperature driver: no secure work folder left in the Windows Temp folder ($($leftFolders.Count))"
    }
}

# -AllEvents and -ExportEventLogs: the list is in the run, the .evtx files
# are next to it and never in the run folder or the zip.
if ($Mode -eq 'Quick') {
    Assert-That (Test-Path (Join-Path $runDir.FullName 'events_all.json')) 'events_all.json exists'
    $allEvents = Read-Json 'events_all.json'
    Assert-That (@($allEvents.events).Count -le 2000) 'events_all.json: at most 2,000 events'
    Assert-That ((Get-Item (Join-Path $runDir.FullName 'events_all.json')).Length -le 2500000) 'events_all.json: at most 2.5 MB'
    $logFolder = @(Get-ChildItem -LiteralPath $OutputDir -Directory -Filter 'PCDoctor-eventlogs-*')[0]
    Assert-That ($null -ne $logFolder) 'an event logs folder was made next to the run'
    if ($logFolder) {
        Assert-That (Test-Path (Join-Path $logFolder.FullName 'System.evtx')) 'System.evtx was saved'
        Assert-That (-not (Test-Path (Join-Path $logFolder.FullName 'Security.evtx'))) 'the Security log was not saved'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $inZip = [System.IO.Compression.ZipFile]::OpenRead($zip.FullName)
    try { $names = @($inZip.Entries | ForEach-Object { $_.FullName }) } finally { $inZip.Dispose() }
    Assert-That (@($names | Where-Object { $_ -like '*.evtx' }).Count -eq 0) 'no .evtx file is in the zip'
}

# The privacy rule, checked on the real output: no computer name, no user name.
$everything = (Get-ChildItem -LiteralPath $runDir.FullName -File | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
Assert-That ($everything -notmatch ('(?i)' + [regex]::Escape($env:COMPUTERNAME))) "computer name ($env:COMPUTERNAME) appears nowhere in the run"
Assert-That ($everything -notmatch ('(?i)\b' + [regex]::Escape($env:USERNAME) + '\b')) "user name ($env:USERNAME) appears nowhere in the run"
Assert-That ($everything -notmatch '(?i)serial\s*number\s*[:=]\s*[A-Z0-9]') 'no serial numbers in the run'

Write-Host ''
Write-Host "Run folder: $($runDir.FullName)"
if ($env:GITHUB_OUTPUT) { Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "run_dir=$($runDir.FullName)" }
if ($failures.Count -gt 0) {
    Write-Host "$($failures.Count) check(s) failed." -ForegroundColor Red
    exit 1
}
Write-Host 'All checks passed.' -ForegroundColor Green
exit 0
