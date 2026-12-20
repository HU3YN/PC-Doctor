<#
.SYNOPSIS
    PC Doctor network test: for "my internet is slow" and "the Wi-Fi drops".

.DESCRIPTION
    For the chosen time (2 minutes unless you choose otherwise) it pings,
    once a second each:
      - the router (the PC's default gateway), to test the PC's own link
        (Wi-Fi signal, cable, adapter, driver);
      - 1.1.1.1 and 8.8.8.8 (Cloudflare's and Google's public DNS servers,
        by IP address), to test the line beyond the router (modem, ISP).
    It records how many pings were lost, the round-trip times (minimum,
    median, 95th percentile, maximum), the jitter and the runs of lost pings.
    Then it times 5 DNS lookups of www.msftconnecttest.com (the name
    Windows' own internet check uses) sent straight to the PC's DNS server.
    It reads the active adapter (Wi-Fi or Ethernet, model, link speed,
    driver version and date) and, for Wi-Fi, every 10 seconds the signal,
    RSSI, band, channel and radio type from `netsh wlan show interfaces`.

    It contacts the router, 1.1.1.1, 8.8.8.8 and the PC's own DNS server
    and nothing else. It downloads nothing and changes nothing on this PC.
    The result never holds the network's name (SSID), the access point's
    address (BSSID), the adapter's MAC address or any IP address of the PC
    or the router: only the measurements.

    netsh is translated into the language of Windows. Its Wi-Fi details are
    read by their English names; on Windows in another language only the
    signal percentage is read and the result says so.

    The result is a normal PC Doctor run (manifest.json with "network_test",
    specs.json) in a zip in the "runs" folder, sent only when asked to.
    It needs no administrator rights.

.PARAMETER Seconds
    How long to test, 5 to 14400 seconds. Without it, the script asks (or
    uses 120 with -NonInteractive).

.PARAMETER Label
    A note to recognise this run by. Never a customer's name.

.PARAMETER OutputDir
    Where run folders go. Default: a "runs" folder next to this script.

.PARAMETER UploadUrl
    Address of a PC Doctor server to send the result to.

.PARAMETER NoSpecs
    Do not read the PC specs (faster; the run then has no specs.json).

.PARAMETER NonInteractive
    Ask nothing (started by the PC Doctor window or a script).

.PARAMETER ProgressJson
    Set by the PC Doctor window: a file to write the test's progress to,
    about once a second (docs/run-format.md, "Progress file").

.PARAMETER StopFile
    Set by the PC Doctor window: the test stops, as if Q was pressed, once
    this file exists. The result so far is still saved.

.EXAMPLE
    .\Test-PCDoctorNetwork.ps1 -Seconds 600
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 14400)]
    [int]$Seconds = 0,
    [string]$Label = '',
    [string]$OutputDir = '',
    [string]$UploadUrl = '',
    [switch]$NoSpecs,
    [switch]$NoZip,
    [switch]$NonInteractive,
    [string]$ProgressJson = '',
    [string]$StopFile = ''
)

$ErrorActionPreference = 'Continue'
# As administrator (it does not need to be, but someone may start it from an
# administrator console), modules load only from Windows' and Program Files'
# folders, as in Collect-PCDoctor.ps1.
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
Import-Module (Join-Path $scriptDir 'PCDoctorNetworkTest.psm1') -Force -DisableNameChecking
# For the PC Doctor window, which runs this with a hidden window.
$progress = New-PCDoctorProgressWriter -Path $ProgressJson -StopFile $StopFile -Kind 'network'
trap {
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message ('The network test stopped on an error: ' + $_.Exception.Message)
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
function Exit-NetworkTest([int]$Code) {
    $env:PATH = $userPath
    $env:PSModulePath = $userModulePath
    exit $Code
}

Write-Host ''
Write-Host "PC Doctor network test $version" -ForegroundColor Cyan
Write-Host 'It pings the router and two public servers once a second, times a few DNS lookups and reads the Wi-Fi signal.'
Write-Host 'It downloads nothing and changes nothing on this PC.'
Write-Host ''

if ($Seconds -eq 0) {
    if ($interactive) {
        Write-Host '  1) 2 minutes   (a quick look)'
        Write-Host '  2) 10 minutes  (to catch drops that come and go)'
        Write-Host '  3) 30 minutes'
        $choice = (Read-PCDoctorAnswer -Prompt '  Choose 1, 2 or 3 [1]').Trim()
        switch ($choice) {
            '2' { $Seconds = 600 }
            '3' { $Seconds = 1800 }
            default { $Seconds = 120 }
        }
        Write-Host ''
    } else {
        $Seconds = 120
    }
}
if ($Seconds -lt 5) { $Seconds = 5 }

$Label = Protect-PCDoctorText -Text $Label -MaxLength 200
if (-not $Label) {
    $Label = $(if ($Seconds % 60 -eq 0) { "Network test ($($Seconds / 60) min)" } else { "Network test ($Seconds s)" })
}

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
$runName = 'PCDoctor-nettest-' + $started.ToString('yyyyMMdd-HHmmss')
$runDir = Join-Path $OutputDir $runName
try {
    New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "Cannot create the output folder $runDir : $($_.Exception.Message)" -ForegroundColor Red
    Complete-PCDoctorProgress -Writer $progress -Outcome 'error' -Message 'The folder for the result could not be created.'
    Exit-NetworkTest 1
}
# For the PC Doctor window, as the memory test does. Not written through a
# link someone put there.
$progressFile = Join-Path $OutputDir 'network-test-progress.txt'
function Write-ProgressFile([string]$Text) {
    try {
        $existing = Get-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
        if ($existing -and ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
        [System.IO.File]::WriteAllText($progressFile, $Text, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

$noLive = ConvertTo-PCDoctorNetworkProgressLive -Names @() -Last @() -Lost @() -Rounds 0 -Samples @{}
Write-PCDoctorProgress -Writer $progress -Phase 'Reading PC specs and the network adapter' -Percent 0 -RemainingSeconds ($Seconds + 5) -Live $noLive -Force
if (-not $NoSpecs) {
    Write-Step 'Reading PC specs ...'
    $specs = Get-PCDoctorSpecs
    Write-PCDoctorJson -Object $specs -Path (Join-Path $runDir 'specs.json')
}

# ---- the adapter ----------------------------------------------------------
Write-Step 'Finding the network adapter in use ...'
$route = Get-PCDoctorNetworkRoute
$adapter = Get-PCDoctorNetworkAdapterFacts -Route $route
$gatewayFound = ($null -ne $route -and $null -ne $route.Gateway)
if ($route) {
    $kindText = switch ($adapter.kind) { 'wifi' { 'Wi-Fi' } 'ethernet' { 'Ethernet (cable)' } default { 'other' } }
    $speedText = $(if ($null -ne $adapter.link_speed_mbps) { "$($adapter.link_speed_mbps) Mbit/s link" } else { 'link speed unknown' })
    Write-Step ("  {0}: {1}, {2}, driver {3} ({4})" -f $kindText, $adapter.description, $speedText, $adapter.driver_version, $adapter.driver_date)
    if ($adapter.virtual -eq $true) {
        $warnings.Add('The adapter with the default route is a virtual one (a VPN or a virtual machine switch); the numbers are for that path.')
    }
} else {
    $warnings.Add('No network adapter with a router (default gateway) was found: the PC may not be connected.')
    Write-Host '  ! No adapter with a router (default gateway) was found. The PC may not be connected.' -ForegroundColor Yellow
}

# ---- the pings ------------------------------------------------------------
$publicHosts = Get-PCDoctorNetworkPublicHosts
$names = New-Object System.Collections.Generic.List[string]
$addresses = New-Object System.Collections.Generic.List[object]
if ($gatewayFound) { $names.Add('router'); $addresses.Add($route.Gateway) }
foreach ($name in $publicHosts) { $names.Add($name); $addresses.Add([System.Net.IPAddress]::Parse($name)) }
$samples = @{}
foreach ($name in $names) { $samples[$name] = New-Object System.Collections.Generic.List[object] }
$lostCounts = New-Object int[] $names.Count
$wifiSamples = New-Object System.Collections.Generic.List[object]
$progressLive = $noLive
$wifiProblem = ''
$wifiSignal = $null
$isWifi = ($adapter.kind -eq 'wifi')
function Read-WifiSample {
    $text = Get-PCDoctorWlanText
    $blocks = ConvertFrom-PCDoctorWlanInterfaces -Text $text
    $chosen = Select-PCDoctorWlanInterface -Interfaces $blocks -Description $adapter.description
    if ($null -eq $chosen -and -not $script:wifiProblem) { $script:wifiProblem = Get-PCDoctorWlanReadProblem -Text $text }
    if ($null -ne $chosen -and $chosen.Contains('signal_pct')) { $script:wifiSignal = $chosen['signal_pct'] }
    $wifiSamples.Add($chosen)
}

$pings = New-PCDoctorNetworkPingers -Count $names.Count
Write-Host ''
Write-Host ("  Testing for {0} s. Press Q or Esc to stop early; the result so far is kept." -f $Seconds) -ForegroundColor Cyan
Write-Host ''
$oldTreat = $null
try { $oldTreat = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch { }
$clock = [System.Diagnostics.Stopwatch]::StartNew()
$stoppedEarly = $false
$wifiEvery = Get-PCDoctorNetworkWifiInterval
$lastFile = [datetime]::MinValue
try {
    for ($round = 0; $round -lt $Seconds; $round++) {
        $results = Invoke-PCDoctorNetworkPingRound -Pings $pings -Addresses $addresses.ToArray()
        for ($i = 0; $i -lt $names.Count; $i++) {
            $samples[$names[$i]].Add($results[$i])
            if ($null -eq $results[$i]) { $lostCounts[$i]++ }
        }
        if ($isWifi -and ($round % $wifiEvery -eq 0)) { Read-WifiSample }
        $line = Format-PCDoctorNetworkProgress -Elapsed ($round + 1) -Total $Seconds -Names $names.ToArray() -Last $results -Lost $lostCounts
        $width = 79
        try { $width = [math]::Max(40, [Console]::WindowWidth - 1) } catch { }
        if ($line.Length -gt $width) { $line = $line.Substring(0, $width) }
        $anyLost = $false
        foreach ($r in $results) { if ($null -eq $r) { $anyLost = $true } }
        Write-Host ("`r" + $line.PadRight($width)) -NoNewline -ForegroundColor $(if ($anyLost) { 'Yellow' } else { 'Gray' })
        if (((Get-Date) - $lastFile).TotalSeconds -ge 2) { Write-ProgressFile $line; $lastFile = Get-Date }
        $progressLive = ConvertTo-PCDoctorNetworkProgressLive -Names $names.ToArray() -Last $results -Lost $lostCounts -Rounds ($round + 1) `
            -Samples $samples -WifiSignal $wifiSignal
        Write-PCDoctorProgress -Writer $progress -Phase 'Pinging the router and two public servers' -Percent (95.0 * ($round + 1) / $Seconds) `
            -RemainingSeconds ($Seconds - $round - 1 + 3) -Live $progressLive
        if ((Test-PCDoctorNetworkStopKey) -or (Test-PCDoctorStopRequested -Writer $progress)) { $stoppedEarly = $true; break }
        # One round a second: wait for the next whole second of the test.
        $waitMs = [int64](($round + 1) * 1000) - [int64]$clock.ElapsedMilliseconds
        if ($waitMs -gt 0 -and $round -lt $Seconds - 1) { Start-Sleep -Milliseconds ([int]$waitMs) }
    }
} finally {
    if ($null -ne $oldTreat) { try { [Console]::TreatControlCAsInput = $oldTreat } catch { } }
    foreach ($p in $pings) { try { $p.Dispose() } catch { } }
}
$testSeconds = $clock.Elapsed.TotalSeconds
Write-Host ''
if ($stoppedEarly) { Write-Step 'Stopped early, as asked.' }
if ($isWifi) { Read-WifiSample }

# ---- DNS -------------------------------------------------------------------
$dnsName = Get-PCDoctorNetworkDnsName
$dnsTimes = New-Object System.Collections.Generic.List[object]
$dnsKind = $null
$dnsServer = $null
if ($route -and @($route.DnsServers).Count -gt 0) {
    $dnsServer = @($route.DnsServers)[0]
    $dnsKind = $(if ($gatewayFound -and $dnsServer.Equals($route.Gateway)) { 'router' } else { 'other' })
    Write-Step "Timing 5 DNS lookups of $dnsName ..."
    Write-PCDoctorProgress -Writer $progress -Phase 'Timing DNS lookups' -Percent 97 -RemainingSeconds 3 -Live $progressLive -Force
    for ($i = 0; $i -lt 5; $i++) {
        $dnsTimes.Add((Measure-PCDoctorDnsLookup -Server $dnsServer -Name $dnsName))
        Start-Sleep -Milliseconds 300
    }
} else {
    $warnings.Add('No DNS server is set for the adapter, so DNS was not timed.')
}
$dns = Get-PCDoctorNetworkDnsStats -Times $dnsTimes.ToArray() -ServerKind $dnsKind -Name $dnsName

$publicSamples = @{}
foreach ($name in $publicHosts) { $publicSamples[$name] = $samples[$name].ToArray() }
$gatewaySamples = $null
if ($gatewayFound) { $gatewaySamples = $samples['router'].ToArray() }
$wifi = $null
if ($isWifi) { $wifi = ConvertTo-PCDoctorWifiRecord -Samples $wifiSamples.ToArray() -Problem $wifiProblem }
$record = ConvertTo-PCDoctorNetworkTestRecord -RequestedSeconds $Seconds -Seconds $testSeconds -StoppedEarly $stoppedEarly `
    -GatewayFound $gatewayFound -GatewaySamples $gatewaySamples -PublicSamples $publicSamples -Dns $dns -Adapter $adapter -Wifi $wifi
Remove-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue

Write-Host ''
foreach ($line in (Format-PCDoctorNetworkTestVerdict -Record $record)) { Write-Host "  $line"; $log.Add($line) }

$finished = Get-Date
$manifest = [ordered]@{
    schema_version = Get-PCDoctorSchemaVersion
    run_id         = [guid]::NewGuid().ToString()
    collector      = [ordered]@{ name = 'pcdoctor-collector-ps'; version = $version; powershell = $PSVersionTable.PSVersion.ToString() }
    started_at     = ConvertTo-PCDoctorIsoTime $started
    finished_at    = ConvertTo-PCDoctorIsoTime $finished
    mode           = 'network_test'
    label          = $Label
    capture        = $null
    is_admin       = $isAdmin
    network_test   = $record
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
$progressMessage = $(if ($stoppedEarly) { 'Stopped before the end, as asked. The result so far is saved.' } else { 'Finished.' })
if ($uploadFailed) { $progressMessage += ' The upload failed; the zip is still on this PC.' }
Complete-PCDoctorProgress -Writer $progress -Outcome $(if ($stoppedEarly) { 'stopped' } else { 'ok' }) -Message $progressMessage -ZipPath $zipPath -Live $progressLive
if ($uploadFailed) { Exit-NetworkTest 2 }
Exit-NetworkTest 0
