<#
.SYNOPSIS
    Fetches PresentMon (Intel's free, open-source frame-time recorder) into the
    collector's "tools" folder.

.DESCRIPTION
    You do not normally need to run this. The collector download (from a
    release or a PC Doctor server) already has PresentMon inside, and a copy
    without it (from git) runs this script by itself at the first capture.
    Run it by hand to prepare a copy for a PC with no internet access.

    It downloads one file - the PresentMon console program - checks that it is
    the exact file expected (SHA-256) and that Intel signed it, and saves it
    next to the collector. Nothing is installed and no setting is changed:
    delete the "tools" folder to undo it.

    Temperatures come from LibreHardwareMonitor, which this script does NOT
    fetch, because it loads a hardware-access driver and that should be your
    decision. Get it from https://github.com/LibreHardwareMonitor/LibreHardwareMonitor
    and switch on Options > Remote Web Server > Run.

.PARAMETER Version
    PresentMon version to fetch. Change it together with -Sha256.

.PARAMETER Sha256
    Expected SHA-256 of the download. The default matches the default version;
    it was recorded from Intel's release by the windows-facts workflow.
#>
[CmdletBinding()]
param(
    [string]$Version = '2.6.0',
    [string]$Sha256 = 'B2A706BC6AD475749E3B7E3409263AA1E6906D45BDCF993F6DBC0F660188F1AF',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---- downloads that try again ----------------------------------------------
# GitHub sends a release file through a signed link that can expire on the way
# ("618 jwt:expired"); a second try works. These functions are the same in
# Get-Tools.ps1, Get-TemperatureTools.ps1 and tests\Probe-CpuTemperature.ps1,
# because each of those scripts must run on its own.
function Get-DownloadRetryDelay {
    # Seconds to wait before the 2nd, 3rd and 4th try.
    return @(2, 5, 10)
}
function Get-DownloadErrorStatus($Failure) {
    # The HTTP status code of a failed download, or 0 when the server sent none
    # (no connection, a timeout). Windows PowerShell 5.1 and PowerShell 7 keep
    # it in different places, and a code that is not a standard one, like
    # GitHub's 618, may be only in the message text.
    $current = $Failure
    if ($current -is [System.Management.Automation.ErrorRecord]) { $current = $current.Exception }
    for ($depth = 0; $null -ne $current -and $depth -lt 10; $depth++) {
        $code = 0
        try {
            if ($current.PSObject.Properties['Response'] -and $null -ne $current.Response -and
                $current.Response.PSObject.Properties['StatusCode'] -and $null -ne $current.Response.StatusCode) {
                $code = [int]$current.Response.StatusCode
            } elseif ($current.PSObject.Properties['StatusCode'] -and $null -ne $current.StatusCode) {
                $code = [int]$current.StatusCode
            }
        } catch { $code = 0 }
        if ($code -gt 0) { return $code }
        $message = ''
        if ($current.PSObject.Properties['Message']) { $message = [string]$current.Message }
        # 5.1: "The remote server returned an error: (618) jwt:expired."
        # 7:   "Response status code does not indicate success: 618 (jwt:expired)."
        if ($message -match '\(([1-9]\d{2})\)' -or $message -match 'status code does not indicate success:\s*([1-9]\d{2})\b') {
            return [int]$Matches[1]
        }
        $next = $null
        if ($current.PSObject.Properties['InnerException']) { $next = $current.InnerException }
        $current = $next
    }
    return 0
}
function Test-RetryableDownloadError($Failure) {
    # True when trying the download again may work: no connection, a timeout,
    # a server error (5xx, and GitHub's 618), "too many requests" (429) or
    # "request timeout" (408). Any other answer (404, 403...) is final.
    $status = Get-DownloadErrorStatus $Failure
    if ($status -gt 0) { return ($status -ge 500 -or $status -eq 429 -or $status -eq 408) }
    $networkErrors = @('WebException', 'HttpRequestException', 'TimeoutException', 'TaskCanceledException', 'OperationCanceledException', 'SocketException')
    $current = $Failure
    if ($current -is [System.Management.Automation.ErrorRecord]) { $current = $current.Exception }
    for ($depth = 0; $null -ne $current -and $depth -lt 10; $depth++) {
        for ($type = $current.GetType(); $null -ne $type; $type = $type.BaseType) {
            if ($networkErrors -contains $type.Name) { return $true }
        }
        $next = $null
        if ($current.PSObject.Properties['InnerException']) { $next = $current.InnerException }
        $current = $next
    }
    return $false
}
function Invoke-DownloadWithRetry([string]$Url, [string]$OutFile, [int]$TimeoutSec) {
    # Saves $Url to $OutFile, trying up to 4 times when the failure may pass.
    # Every try asks for $Url itself, so GitHub hands out a fresh link. A part
    # of the file left by a failed try is deleted. The last error is thrown.
    $delays = @(Get-DownloadRetryDelay)
    $attempts = $delays.Count + 1
    for ($attempt = 1; $attempt -le $attempts; $attempt++) {
        try {
            Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -TimeoutSec $TimeoutSec
            return
        } catch {
            $failure = $_
            Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
            if ($attempt -ge $attempts -or -not (Test-RetryableDownloadError $failure)) { throw $failure }
            $reason = [string]$failure.Exception.Message
            if ($reason -match '\(([1-9]\d{2})\)\s*([^.]*)' -or $reason -match 'success:\s*([1-9]\d{2})\s*\(([^)]*)\)') {
                $reason = ('{0} {1}' -f $Matches[1], $Matches[2]).Trim()
            }
            $wait = $delays[$attempt - 1]
            Write-Host "Download failed ($reason) - trying again in $wait s (attempt $($attempt + 1) of $attempts)" -ForegroundColor Yellow
            Start-Sleep -Seconds $wait
        }
    }
}
$toolsDir = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'tools'
$fileName = "PresentMon-$Version-x64.exe"
$target = Join-Path $toolsDir $fileName
$url = "https://github.com/GameTechDev/PresentMon/releases/download/v$Version/$fileName"

if ((Test-Path -LiteralPath $target) -and -not $Force) {
    Write-Host "PresentMon $Version is already here: $target"
    exit 0
}

New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null
$download = "$target.download"
Write-Host "Downloading $url"
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Invoke-DownloadWithRetry -Url $url -OutFile $download -TimeoutSec 60
} catch {
    Write-Host "Download failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'You can also download it by hand from https://github.com/GameTechDev/PresentMon/releases'
    Write-Host "and put the PresentMon-...-x64.exe file in: $toolsDir"
    exit 1
}

$actual = (Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash
if ($actual -ne $Sha256.ToUpperInvariant()) {
    Remove-Item -LiteralPath $download -Force
    Write-Host 'The downloaded file is not the one expected, so it was deleted.' -ForegroundColor Red
    Write-Host "  expected SHA-256: $Sha256"
    Write-Host "  actual SHA-256:   $actual"
    exit 1
}

$signature = Get-AuthenticodeSignature -LiteralPath $download
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Intel Corporation') {
    Remove-Item -LiteralPath $download -Force
    Write-Host "The file's signature is not a valid Intel signature ($($signature.Status)), so it was deleted." -ForegroundColor Red
    exit 1
}

Move-Item -LiteralPath $download -Destination $target -Force
Write-Host "Saved and verified (SHA-256 and Intel signature): $target" -ForegroundColor Green
exit 0
