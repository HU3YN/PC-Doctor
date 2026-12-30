<#
.SYNOPSIS
    Builds PC Doctor for Windows: one zip with a trimmed Python, the
    analysis, the collector and the one-window app, so the PC needs nothing
    installed.

.DESCRIPTION
    Runs on Windows (GitHub Actions or your own PC). Every third-party file
    is downloaded from its publisher and checked against the SHA-256 pinned
    in portable.json (Python) or temperature-tools.json and Get-Tools.ps1
    (the collector's tools). The analysis needs only Python's standard
    library, so no Python package is downloaded.

    The zip holds one folder, PCDoctor:

      PC Doctor.cmd        double-click to start
      README.txt
      python\              Python with the PC Doctor analysis
      app\collector\       the tests and checks
      app\launcher\        the PC Doctor window and its icon

.PARAMETER Output
    Folder for the zip. Default: dist (under the repository).

.EXAMPLE
    .\launcher\Build-Portable.ps1
#>
[CmdletBinding()]
param(
    [string]$Output
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is many times slower with the bar
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Output) { $Output = Join-Path $repo 'dist' }
$Output = [System.IO.Path]::GetFullPath($Output)
$pins = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'portable.json') -Raw | ConvertFrom-Json

$work = Join-Path $Output 'portable-build'
$bundle = Join-Path $work 'PCDoctor'
$zip = Join-Path $Output 'PCDoctor-dashboard-windows.zip'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Path $bundle -Force | Out-Null

function Write-Step([string]$Text) { Write-Host "== $Text" -ForegroundColor Cyan }

function Get-Pinned($Pin, [string]$File) {
    Write-Host "   $($Pin.url)"
    # curl.exe ships with Windows 10 and later; Windows PowerShell's
    # Invoke-WebRequest dropped the large GitHub release download in CI.
    & curl.exe --fail --location --silent --show-error --retry 2 --output $File $Pin.url
    if ($LASTEXITCODE -ne 0 -and $Pin.url -match '^https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/') {
        # A moved or renamed release file: show what that release does have,
        # with the SHA-256 GitHub records for each, to fix the pin with.
        try {
            $release = Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/$($Matches[1])/$($Matches[2])/releases/tags/$($Matches[3])"
            Write-Host "   The release $($Matches[3]) has:"
            $release.assets | ForEach-Object { Write-Host "     $($_.name)  $($_.size) bytes  $($_.digest)" }
        } catch {
            Write-Host "   No release $($Matches[3]) was found. The newest releases:"
            $owner = $Matches[1]; $name = $Matches[2]
            try {
                Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/$owner/$name/releases?per_page=4" | ForEach-Object {
                    Write-Host "     $($_.tag_name):"
                    $_.assets | ForEach-Object { Write-Host "       $($_.name)  $($_.size) bytes  $($_.digest)" }
                }
            } catch { Write-Host "     (could not list them: $($_.Exception.Message))" }
        }
    }
    Invoke-Checked "Downloading $($Pin.url)"
    $actual = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
    if (-not $Pin.sha256) {
        throw "No SHA-256 is pinned for $($Pin.url). It downloaded as $actual. Check it with the publisher, then put it in launcher\portable.json."
    }
    if ($actual -ne $Pin.sha256.ToLowerInvariant()) {
        throw "$($Pin.url) does not match its pin.`n  expected SHA-256: $($Pin.sha256)`n  actual SHA-256:   $actual"
    }
}

function Invoke-Checked([string]$What) {
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

# 1. Python, from the PSF's nuget package (a zip; the interpreter is in tools\).
Write-Step "Python $($pins.python.version)"
$nupkg = Join-Path $work 'python.zip'
Get-Pinned $pins.python $nupkg
$unpacked = Join-Path $work 'python-package'
[System.IO.Compression.ZipFile]::ExtractToDirectory($nupkg, $unpacked)
Move-Item -LiteralPath (Join-Path $unpacked 'tools') -Destination (Join-Path $bundle 'python')
$python = Join-Path $bundle 'python\python.exe'
# -I (isolated) on every run of it: PYTHONPATH, PYTHONHOME and the current
# folder are ignored, so nothing outside the bundle is imported (the
# launcher starts it the same way).
& $python -I --version
Invoke-Checked 'Python'

# 2. The analysis (standard library only) into that Python's site-packages,
#    a copy, so the bundle never points back at this checkout.
Write-Step 'PC Doctor analysis'
$sitePackages = Join-Path $bundle 'python\Lib\site-packages'
Copy-Item -LiteralPath (Join-Path $repo 'workers\pcdoctor_analysis') -Destination $sitePackages -Recurse
& $python -I -c 'import pcdoctor_analysis.report'
Invoke-Checked 'Importing the analysis'

# 3. The collector, with PresentMon and the temperature tools (pinned).
Write-Step 'Collector and its tools'
$collector = Join-Path $repo 'collector'
& $python -I (Join-Path $repo 'api\pcdoctor_api\services\collector_build.py') fetch-tools $collector
Invoke-Checked 'Fetching the collector tools'
New-Item -ItemType Directory -Path (Join-Path $bundle 'app') -Force | Out-Null
$collectorOut = Join-Path $bundle 'app\collector'
Copy-Item -LiteralPath $collector -Destination $collectorOut -Recurse
Remove-Item -LiteralPath (Join-Path $collectorOut 'tests') -Recurse -Force -ErrorAction SilentlyContinue
& $python -I (Join-Path $repo 'api\pcdoctor_api\services\collector_build.py') --require-presentmon `
    --require-temperature-tools $collectorOut (Join-Path $work 'collector-check.zip')
Invoke-Checked 'Checking the collector'

# 4. Trim Python to what the app runs: no pip, headers, import libraries,
#    Tk, SQLite or the venv and ensurepip packages.
Write-Step 'Trimming Python'
$pythonDir = Join-Path $bundle 'python'
foreach ($leftover in @('include', 'libs', 'Scripts', 'tcl', 'Lib\ensurepip', 'Lib\venv', 'Lib\idlelib', 'Lib\tkinter', 'Lib\turtledemo', 'Lib\test', 'Lib\sqlite3', 'Lib\pydoc_data', 'DLLs\sqlite3.dll', 'DLLs\_sqlite3.pyd', 'DLLs\_tkinter.pyd', 'DLLs\tcl86t.dll', 'DLLs\tk86t.dll')) {
    $path = Join-Path $pythonDir $leftover
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}
Get-ChildItem -LiteralPath $sitePackages -Force | Where-Object { $_.Name -ne 'pcdoctor_analysis' -and $_.Name -ne 'README.txt' } |
    Remove-Item -Recurse -Force
& $python -I -c 'import pcdoctor_analysis.report, json, zipfile, csv, html, argparse'
Invoke-Checked 'Importing the analysis after trimming'

# 6. The launcher.
Write-Step 'Launcher'
$launcherOut = Join-Path $bundle 'app\launcher'
New-Item -ItemType Directory -Path $launcherOut -Force | Out-Null
foreach ($name in @('PCDoctor-App.ps1', 'start.pyw', 'pcdoctor.ico')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $launcherOut
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'PC Doctor.cmd') -Destination $bundle
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.txt') -Destination $bundle
$commit = ''
try { $commit = (& git -C $repo rev-parse --short HEAD 2>$null) } catch { }
$version = (Select-String -LiteralPath (Join-Path $repo 'api\pyproject.toml') -Pattern '^version = "(.+)"').Matches[0].Groups[1].Value
Set-Content -LiteralPath (Join-Path $bundle 'VERSION.txt') -Encoding ASCII -Value @(
    "PC Doctor dashboard $version $commit",
    "Python $($pins.python.version)"
)

# 7. The zip and its SHA-256.
Write-Step 'Zip'
Get-ChildItem -LiteralPath $bundle -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
[System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $true)
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$zip.sha256" -Encoding ASCII -Value "$hash  PCDoctor-dashboard-windows.zip"
$size = [math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1)
Write-Host "   $zip  ($size MB)"
Write-Host "   SHA-256 $hash"
