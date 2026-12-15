<#
.SYNOPSIS
    Model speed on this PC, in one command: PyTorch and ONNX Runtime, CPU and
    (with an NVIDIA card) GPU. Ends with a table ready for docs/results.md.

.DESCRIPTION
    Run from anywhere, in a normal (not administrator) PowerShell window:

        powershell -ExecutionPolicy Bypass -File ml\frames\Run-Benchmark.ps1

    What it does, each step stopping with a clear message if it fails:
      1. finds Python 3.11 or newer (the py launcher, or python on the PATH);
      2. makes ml\frames\.venv and installs PyTorch, ONNX Runtime and the
         analysis package into it (nothing outside that folder; delete it to
         undo). PyTorch comes from pytorch.org's CUDA 12.8 index, the first
         CUDA version with builds for RTX 50-series cards; -CpuOnly uses the
         CPU index instead;
      3. trains the model if there are no weights yet (about a minute);
      4. exports it to ONNX and checks ONNX Runtime gives the same answers;
      5. times every engine (benchmark.py) and writes out\benchmark.json;
      6. prints out\benchmark.md, the table for docs/results.md.

    The table says which engines really ran on the GPU. ONNX Runtime needs
    CUDA and cuDNN libraries it can find; when it cannot, that engine is
    listed under "Did not run, or stopped" with the reason, never timed on
    the CPU and called GPU. Every timed engine's answers are also checked
    against PyTorch on the CPU. Downloads: about 3 GB with CUDA, about 300 MB with -CpuOnly.

.PARAMETER CpuOnly
    CPU builds of PyTorch and ONNX Runtime: a much smaller download, no GPU.

.PARAMETER TorchIndex
    Where PyTorch is installed from. Default: CUDA 12.8 builds.

.PARAMETER Repeats
    Timed calls per engine and batch size. Default 200.

.PARAMETER Retrain
    Train the model again even when out\model.pt exists.
#>
[CmdletBinding()]
param(
    [switch]$CpuOnly,
    [string]$TorchIndex = 'https://download.pytorch.org/whl/cu128',
    [ValidateRange(2, 10000)]
    [int]$Repeats = 200,
    [switch]$Retrain
)

# Continue, not Stop: Windows PowerShell 5.1 turns a program's warnings on
# stderr (pip prints some) into errors under Stop. Every program's exit code
# is checked instead (Invoke-Checked).
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$repo = Split-Path -Parent (Split-Path -Parent $here)
$venv = Join-Path $here '.venv'
$py = Join-Path $venv 'Scripts\python.exe'

function Step([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }

function Invoke-Checked([string]$What, [string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

function Find-Python {
    # The py launcher knows every installed Python; try the newest first.
    if (Get-Command py.exe -ErrorAction SilentlyContinue) {
        foreach ($version in @('3.13', '3.12', '3.11')) {
            & py.exe "-$version" -c 'import sys' 2>$null
            if ($LASTEXITCODE -eq 0) { return , @('py.exe', "-$version") }
        }
    }
    $python = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($python -and $python.Source -notmatch 'WindowsApps') {
        & $python.Source -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'
        # The comma keeps a one-item list a list ($found[0] is then the path).
        if ($LASTEXITCODE -eq 0) { return , @($python.Source) }
    }
    return $null
}

if ($CpuOnly) { $TorchIndex = 'https://download.pytorch.org/whl/cpu' }

try {
    Step 'Python'
    if (-not (Test-Path -LiteralPath $py)) {
        $found = Find-Python
        if (-not $found) {
            throw 'Python 3.11 or newer was not found. Install it from python.org (tick "Add python.exe to PATH"), then run this again.'
        }
        Write-Host "Making $venv with $($found -join ' ')"
        $base = $found[0]
        $extra = @($found | Select-Object -Skip 1)
        Invoke-Checked 'Making the virtual environment' $base ($extra + @('-m', 'venv', $venv))
    }
    Invoke-Checked 'Python' $py @('--version')

    Step "Installing PyTorch from $TorchIndex (the first time downloads a lot; later runs are quick)"
    Invoke-Checked 'pip upgrade' $py @('-m', 'pip', 'install', '--quiet', '--upgrade', 'pip')
    # pip sees a CUDA build (2.x+cu128) as newer than the CPU one (2.x+cpu),
    # so -CpuOnly after a CUDA run would keep the CUDA build: remove it first.
    $installed = [string](& $py -c "import importlib.metadata as m, importlib.util as u; print(m.version('torch') if u.find_spec('torch') else '')")
    if ($CpuOnly -and $installed.Trim() -and -not $installed.Trim().EndsWith('+cpu')) {
        Write-Host "Removing PyTorch $($installed.Trim()) to install the CPU build"
        Invoke-Checked 'Removing the CUDA PyTorch' $py @('-m', 'pip', 'uninstall', '--yes', '--quiet', 'torch')
    }
    Invoke-Checked 'Installing PyTorch' $py @('-m', 'pip', 'install', '--upgrade', 'torch', '--index-url', $TorchIndex)

    Step 'Installing ONNX Runtime and the analysis package'
    # [cuda,cudnn]: the CUDA and cuDNN libraries ONNX Runtime's GPU engine
    # needs, as pip packages (onnxruntime 1.21+; loaded by benchmark.py).
    $runtime = if ($CpuOnly) { 'onnxruntime' } else { 'onnxruntime-gpu[cuda,cudnn]' }
    # Only one of the two may be installed: they are the same Python package.
    $other = if ($CpuOnly) { 'onnxruntime-gpu' } else { 'onnxruntime' }
    & $py -m pip uninstall --yes --quiet $other 2>$null | Out-Null
    Invoke-Checked 'Installing ONNX Runtime' $py @('-m', 'pip', 'install', '--upgrade', 'onnx', 'onnxscript', $runtime, 'numpy', 'pytest', '-e', (Join-Path $repo 'workers'))

    Step 'What this PC offers'
    Invoke-Checked 'Reading the GPU' $py @((Join-Path $here 'envinfo.py'))

    Push-Location -LiteralPath $here
    try {
        if ($Retrain -or -not (Test-Path -LiteralPath (Join-Path $here 'out\model.pt'))) {
            Step 'Training the model (synthetic data, about a minute)'
            Invoke-Checked 'Training' $py @('train.py')
        } else {
            Write-Host 'Using the trained model in out\model.pt (-Retrain to train again).'
        }
        Step 'Exporting to ONNX and checking it gives the same answers'
        Invoke-Checked 'The ONNX export check' $py @('export_onnx.py')
        Step "Timing every engine ($Repeats calls per cell)"
        Invoke-Checked 'The benchmark' $py @('benchmark.py', '--repeats', [string]$Repeats)
        Step 'The table for docs/results.md'
        Invoke-Checked 'The summary' $py @('summary.py')
    } finally { Pop-Location }

    Write-Host ''
    Write-Host "Done. Send ml\frames\out\benchmark.md (and benchmark.json): they name the hardware only, no computer or user name." -ForegroundColor Green
    exit 0
} catch {
    Write-Host ''
    Write-Host "Stopped: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
