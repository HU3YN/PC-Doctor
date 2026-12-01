<#
.SYNOPSIS
    Fetches the files the collector needs to read CPU temperature: PawnIO's
    installer and LibreHardwareMonitorLib with its libraries.

.DESCRIPTION
    You do not normally need to run this. The collector download (from a
    release or a PC Doctor server) already has these files, and a copy from
    git runs this script by itself when you agree to the temperature driver
    during a capture.

    Every file comes from temperature-tools.json next to this script:
      * PawnIO_setup.exe from PawnIO's GitHub release - kept only if its
        SHA-256 is the pinned one and namazso signed it;
      * each library package from nuget.org - its SHA-256 is checked before
        anything is read from it, only the one DLL named is taken, and that
        DLL is kept only if its own SHA-256 is the pinned one.
    Nothing is installed by this script and no setting is changed: it only
    writes into the "tools" folder. Delete that folder to undo it.
#>
[CmdletBinding()]
param([switch]$Force)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$toolsDir = Join-Path $here 'tools'
$libDir = Join-Path $toolsDir 'lhm'

function Get-Sha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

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

function Save-Download([string]$Url, [string]$Path, [string]$Sha256) {
    # Downloads to a temporary name and keeps the file only if its SHA-256 is
    # the pinned one.
    $partial = "$Path.download"
    Invoke-DownloadWithRetry -Url $Url -OutFile $partial -TimeoutSec 120
    $actual = Get-Sha256 $partial
    if ($actual -ne $Sha256.ToUpperInvariant()) {
        Remove-Item -LiteralPath $partial -Force
        throw "not the expected file (SHA-256 $actual, expected $Sha256): $Url"
    }
    Move-Item -LiteralPath $partial -Destination $Path -Force
}

try {
    $pins = Get-Content -LiteralPath (Join-Path $here 'temperature-tools.json') -Raw | ConvertFrom-Json
} catch {
    Write-Host "temperature-tools.json could not be read: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    New-Item -ItemType Directory -Path $libDir -Force | Out-Null

    # PawnIO's installer.
    $installer = Join-Path $toolsDir ([string]$pins.pawnio.file)
    if ($Force -or -not (Test-Path -LiteralPath $installer) -or (Get-Sha256 $installer) -ne ([string]$pins.pawnio.sha256).ToUpperInvariant()) {
        Write-Host "Downloading $($pins.pawnio.url)"
        Save-Download ([string]$pins.pawnio.url) $installer ([string]$pins.pawnio.sha256)
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $installer
    $signer = [regex]::Escape([string]$pins.pawnio.signer)
    if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch "(^|,\s*)(CN|O)=`"?$signer") {
        Remove-Item -LiteralPath $installer -Force
        throw "the PawnIO installer does not carry a valid signature from $($pins.pawnio.signer) ($($signature.Status)), so it was deleted"
    }

    # The libraries.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    foreach ($library in @($pins.libraries)) {
        $entryName = [string]$library.dll
        $dllName = ($entryName -split '/')[-1]
        if ($dllName -notmatch '^[A-Za-z0-9._-]+\.dll$') { throw "not a library name: $entryName" }
        $dll = Join-Path $libDir $dllName
        if (-not $Force -and (Test-Path -LiteralPath $dll) -and (Get-Sha256 $dll) -eq ([string]$library.dll_sha256).ToUpperInvariant()) { continue }
        $url = 'https://api.nuget.org/v3-flatcontainer/{0}/{1}/{0}.{1}.nupkg' -f $library.id, $library.version
        $package = Join-Path $toolsDir ('{0}.{1}.nupkg' -f $library.id, $library.version)
        Write-Host "Downloading $url"
        Save-Download $url $package ([string]$library.sha256)
        try {
            $archive = [System.IO.Compression.ZipFile]::OpenRead($package)
            try {
                $entry = $archive.Entries | Where-Object { $_.FullName -eq $entryName } | Select-Object -First 1
                if (-not $entry) { throw "$entryName is not in $($library.id) $($library.version)" }
                $partial = "$dll.download"
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $partial, $true)
            } finally { $archive.Dispose() }
        } finally { Remove-Item -LiteralPath $package -Force -ErrorAction SilentlyContinue }
        if ((Get-Sha256 $partial) -ne ([string]$library.dll_sha256).ToUpperInvariant()) {
            Remove-Item -LiteralPath $partial -Force
            throw "$dllName from $($library.id) is not the pinned file, so it was deleted"
        }
        Move-Item -LiteralPath $partial -Destination $dll -Force
    }
} catch {
    Write-Host "The temperature files could not be fetched: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
Write-Host "Saved and verified (SHA-256; PawnIO's installer also by its signature): $toolsDir" -ForegroundColor Green
exit 0
