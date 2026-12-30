<#
.SYNOPSIS
    Builds the portable PC Doctor dashboard for Windows: one zip with Python,
    the built dashboard, the collector and Tesseract inside, so the master PC
    needs nothing installed.

.DESCRIPTION
    Runs on Windows (GitHub Actions or your own PC) with Node.js 20+ for the
    dashboard build and 7-Zip for unpacking Tesseract. Every third-party file
    is downloaded from its publisher and checked against the SHA-256 pinned in
    portable.json (Python, Tesseract), api\requirements.lock (every Python
    package, as in the Docker image) or temperature-tools.json and
    Get-Tools.ps1 (the collector's tools).

    The zip holds one folder, PCDoctor:

      PC Doctor.cmd        double-click to start
      README.txt
      python\              Python with the PC Doctor server installed
      tesseract\           Tesseract OCR (photo reading)
      app\web\             the built dashboard
      app\collector\       the collector offered for download
      app\launcher\        the tray launcher and its icon

.PARAMETER Output
    Folder for the zip. Default: dist (under the repository).

.PARAMETER SkipTesseract
    Leave Tesseract out (photo reading then says it is not installed).

.EXAMPLE
    .\launcher\Build-Portable.ps1
#>
[CmdletBinding()]
param(
    [string]$Output,
    [switch]$SkipTesseract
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

# 2. The PC Doctor server and the analysis into that Python (not editable: the
#    bundle must not point back at this checkout). Every dependency at the
#    exact version and SHA-256 in api\requirements.lock, wheels only, as the
#    Docker image does; then this repository's two packages, built with the
#    locked setuptools and nothing else downloaded. The lock has the photo,
#    AI helper and queue extras, so ANTHROPIC_API_KEY in .env works here too.
Write-Step 'PC Doctor server packages'
& $python -I -m ensurepip --default-pip
Invoke-Checked 'ensurepip'
& $python -I -m pip install --disable-pip-version-check --no-warn-script-location --no-cache-dir `
    --require-hashes --only-binary ':all:' -r (Join-Path $repo 'api\requirements.lock')
Invoke-Checked 'pip install (locked dependencies)'
& $python -I -m pip install --disable-pip-version-check --no-warn-script-location --no-cache-dir `
    --no-deps --no-build-isolation (Join-Path $repo 'workers') (Join-Path $repo 'api')
Invoke-Checked 'pip install (PC Doctor)'
& $python -I -m pip check --disable-pip-version-check
Invoke-Checked 'pip check'
# No quotes inside: Windows PowerShell strips them from native arguments.
# Importing main builds the app, so give it a throwaway data folder.
$env:PCDOCTOR_DATA_DIR = Join-Path $work 'import-check'
& $python -I -c 'import pcdoctor_api.main, pcdoctor_analysis, pytesseract, PIL, anthropic'
Invoke-Checked 'Importing the server'
Remove-Item Env:\PCDOCTOR_DATA_DIR

# 3. The dashboard.
Write-Step 'Dashboard'
$web = Join-Path $repo 'web'
if (-not (Test-Path -LiteralPath (Join-Path $web 'dist\index.html'))) {
    & cmd.exe /d /c "npm --prefix `"$web`" ci --no-audit --no-fund && npm --prefix `"$web`" run build"
    Invoke-Checked 'Building the dashboard'
}
New-Item -ItemType Directory -Path (Join-Path $bundle 'app') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $web 'dist') -Destination (Join-Path $bundle 'app\web') -Recurse

# 4. The collector, with PresentMon and the temperature tools (pinned).
Write-Step 'Collector and its tools'
$collector = Join-Path $repo 'collector'
& $python -I (Join-Path $repo 'api\pcdoctor_api\services\collector_build.py') fetch-tools $collector
Invoke-Checked 'Fetching the collector tools'
$collectorOut = Join-Path $bundle 'app\collector'
Copy-Item -LiteralPath $collector -Destination $collectorOut -Recurse
Remove-Item -LiteralPath (Join-Path $collectorOut 'tests') -Recurse -Force -ErrorAction SilentlyContinue
# The same check the release workflow makes: the download must carry the tools.
& $python -I (Join-Path $repo 'api\pcdoctor_api\services\collector_build.py') --require-presentmon `
    --require-temperature-tools $collectorOut (Join-Path $work 'collector-check.zip')
Invoke-Checked 'Checking the collector'

# 5. Tesseract: unpacked from the installer with 7-Zip, never run.
if (-not $SkipTesseract) {
    Write-Step "Tesseract $($pins.tesseract.version)"
    $sevenZip = @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe') |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $sevenZip) { throw '7-Zip is needed to unpack Tesseract (or run with -SkipTesseract).' }
    $setup = Join-Path $work 'tesseract-setup.exe'
    Get-Pinned $pins.tesseract $setup
    $tesseract = Join-Path $bundle 'tesseract'
    & $sevenZip x $setup "-o$tesseract" -y | Out-Null
    Invoke-Checked 'Unpacking Tesseract'
    foreach ($leftover in @('$PLUGINSDIR', 'tesseract-uninstall.exe', 'winpath.exe')) {
        $path = Join-Path $tesseract $leftover
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    & (Join-Path $tesseract 'tesseract.exe') --version
    Invoke-Checked 'Tesseract'
    if (-not (Test-Path -LiteralPath (Join-Path $tesseract 'tessdata\eng.traineddata'))) {
        throw 'Tesseract was unpacked without its English language data.'
    }
}

# 6. The launcher.
Write-Step 'Launcher'
$launcherOut = Join-Path $bundle 'app\launcher'
New-Item -ItemType Directory -Path $launcherOut -Force | Out-Null
foreach ($name in @('PCDoctor-App.ps1', 'PCDoctor-Tray.ps1', 'start.pyw', 'pcdoctor.ico')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $launcherOut
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'PC Doctor.cmd') -Destination $bundle
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.txt') -Destination $bundle
$commit = ''
try { $commit = (& git -C $repo rev-parse --short HEAD 2>$null) } catch { }
$version = (Select-String -LiteralPath (Join-Path $repo 'api\pyproject.toml') -Pattern '^version = "(.+)"').Matches[0].Groups[1].Value
Set-Content -LiteralPath (Join-Path $bundle 'VERSION.txt') -Encoding ASCII -Value @(
    "PC Doctor dashboard $version $commit",
    "Python $($pins.python.version)",
    $(if ($SkipTesseract) { 'Tesseract: not included' } else { "Tesseract $($pins.tesseract.version)" })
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
