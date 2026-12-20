<#
.SYNOPSIS
    Builds PC Doctor's Setup (PCDoctor-Setup-<version>.exe) from the portable
    dashboard zip that Build-Portable.ps1 made.

.DESCRIPTION
    Unzips PCDoctor-dashboard-windows.zip into a fresh folder and packs that
    folder with Inno Setup (PCDoctor.iss), so Setup installs exactly what the
    zip holds. The version is the one in the zip's VERSION.txt. Writes the
    Setup and a .sha256 next to it in -Output.

.PARAMETER Zip
    The portable zip. Default: dist\PCDoctor-dashboard-windows.zip.

.PARAMETER Output
    Folder for the Setup. Default: the zip's folder.

.PARAMETER Iscc
    Inno Setup's compiler. Default: Inno Setup 6 in Program Files, or in
    %LOCALAPPDATA%\Programs (a per-user install).

.EXAMPLE
    .\launcher\Build-Portable.ps1; .\launcher\installer\Build-Installer.ps1
#>
[CmdletBinding()]
param(
    [string]$Zip,
    [string]$Output,
    [string]$Iscc
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $Zip) { $Zip = Join-Path $repo 'dist\PCDoctor-dashboard-windows.zip' }
$Zip = [System.IO.Path]::GetFullPath($Zip)
if (-not $Output) { $Output = Split-Path -Parent $Zip }
$Output = [System.IO.Path]::GetFullPath($Output)
if (-not $Iscc) {
    $Iscc = @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}
if (-not $Iscc -or -not (Test-Path -LiteralPath $Iscc)) { throw 'Inno Setup 6 (ISCC.exe) was not found: install it (Install-InnoSetup.ps1) or pass -Iscc.' }

$work = Join-Path $Output 'installer-build'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Path $work -Force | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory($Zip, $work)
$bundle = Join-Path $work 'PCDoctor'
foreach ($need in @('python\pythonw.exe', 'app\launcher\start.pyw', 'app\launcher\pcdoctor.ico', 'VERSION.txt')) {
    if (-not (Test-Path -LiteralPath (Join-Path $bundle $need))) { throw "The zip has no PCDoctor\$need." }
}
$first = [string](Get-Content -LiteralPath (Join-Path $bundle 'VERSION.txt') -TotalCount 1)
if ($first -cnotmatch '^PC Doctor dashboard (\d{1,9}(?:\.\d{1,9}){0,3})(?:\s|\z)') { throw "VERSION.txt starts '$first', with no version." }
$version = $Matches[1]

Write-Host "== Setup for PC Doctor $version"
& $Iscc /Qp "/DAppVersion=$version" "/DBundleDir=$bundle" "/DOutputDir=$Output" (Join-Path $PSScriptRoot 'PCDoctor.iss')
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed (exit code $LASTEXITCODE)." }
$name = "PCDoctor-Setup-$version.exe"
$setup = Join-Path $Output $name
if (-not (Test-Path -LiteralPath $setup)) { throw "Inno Setup made no $name." }
Remove-Item -LiteralPath $work -Recurse -Force
$hash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$setup.sha256" -Encoding ASCII -Value "$hash  $name"
$size = [math]::Round((Get-Item -LiteralPath $setup).Length / 1MB, 1)
Write-Host "   $setup  ($size MB)"
Write-Host "   SHA-256 $hash"
