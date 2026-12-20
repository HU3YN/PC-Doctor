<#
.SYNOPSIS
    Installs the pinned Inno Setup on a build machine (GitHub's Windows
    runner) and prints the path of its compiler, ISCC.exe.

.DESCRIPTION
    Inno Setup is free (jrsoftware.org) and builds PC Doctor's Setup from
    PCDoctor.iss. It comes from Chocolatey's "innosetup" package at the exact
    version below; Chocolatey checks the SHA-256 of the installer it
    downloads against the one in that package. Change the version here only,
    both workflows use this script. Run it as administrator (as the runner
    does); on your own PC you can instead install Inno Setup 6 yourself and
    pass its ISCC.exe to Build-Installer.ps1.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$version = '6.4.3'

& choco install innosetup --version $version --yes --no-progress --allow-downgrade | Out-Host
if ($LASTEXITCODE -ne 0) { throw "choco install innosetup $version failed (exit code $LASTEXITCODE)." }

$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup was installed, but ISCC.exe was not found.' }
$found = (Get-Item -LiteralPath $iscc).VersionInfo.ProductVersion
Write-Host "Inno Setup $found at $iscc (pinned: $version)"
if (-not ([string]$found).StartsWith($version)) { throw "Expected Inno Setup $version, found $found." }
$iscc
