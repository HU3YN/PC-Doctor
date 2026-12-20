<#
.SYNOPSIS
    Installs the pinned Inno Setup on a build machine (GitHub's Windows
    runner) and prints the path of its compiler, ISCC.exe.

.DESCRIPTION
    Inno Setup is free (jrsoftware.org) and builds PC Doctor's Setup from
    PCDoctor.iss. The copy already on GitHub's Windows runner is used, or
    else Chocolatey's current "innosetup" package; any Inno Setup 6 is
    accepted. Both workflows use this script. Run it as administrator (as the runner
    does); on your own PC you can instead install Inno Setup 6 yourself and
    pass its ISCC.exe to Build-Installer.ps1.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
# GitHub's Windows runner images come with Inno Setup 6 already installed;
# use that copy when it is there. Otherwise install Chocolatey's current
# "innosetup" package (Chocolatey checks the SHA-256 of the installer it
# downloads). A fixed version was pinned first, but Chocolatey no longer
# had it (CI, 2026-12-20), so any Inno Setup 6 is accepted and its version
# is printed in the build log.
function Find-Iscc {
    @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}

$iscc = Find-Iscc
if (-not $iscc) {
    & choco install innosetup --yes --no-progress | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "choco install innosetup failed (exit code $LASTEXITCODE)." }
    $iscc = Find-Iscc
}
if (-not $iscc) { throw 'Inno Setup was installed, but ISCC.exe was not found.' }
# Its version is only logged: ISCC.exe's file version reads 0.0.0.0 on the
# runner and its banner names no version (CI, 2026-12-20); the "Inno Setup 6"
# folder it was found in is the check that it is version 6.
$ErrorActionPreference = 'Continue'
$banner = (& $iscc '/?' 2>&1 | Out-String)
$ErrorActionPreference = 'Stop'
$first = @($banner -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
Write-Host "Inno Setup at ${iscc}: $first"
$iscc
