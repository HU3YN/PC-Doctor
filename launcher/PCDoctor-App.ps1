<#
.SYNOPSIS
    PC Doctor: one window that tests this PC and says what is wrong with it.

.DESCRIPTION
    Press Start. PC Doctor reads the specs and Windows' crash and error
    history, tests the drive speed, stresses the CPU while it watches the
    temperature, power and calculation errors, and tests the memory, one
    after another, with no other windows. While a test runs the window shows
    what is being tested and the live numbers. At the end the results page
    shows in this window: what to replace or fix, the specs, temperatures,
    test results and every crash or error found. Nothing is uploaded; no
    browser, account or server is involved.

    Results are kept in %LOCALAPPDATA%\PC Doctor\diagnoses\<date>\.

.PARAMETER Start
    Start the diagnosis as soon as the window opens (Setup's tick box).

.PARAMETER AutoClose
    For the CI check: close the window when the results are written, with
    exit code 0 only when every test finished and the results page exists.
    Uses no temperature driver.

.PARAMETER CpuSeconds
    How long the CPU stress test runs. Default 300 (5 minutes).
#>
[CmdletBinding()]
param(
    [switch]$Start,
    [switch]$AutoClose,
    [ValidateSet(60, 300)]
    [int]$CpuSeconds = 300
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$appRoot = Split-Path -Parent $PSScriptRoot              # ...\app
$installRoot = Split-Path -Parent $appRoot               # the install folder
$collectorDir = Join-Path $appRoot 'collector'
$pythonExe = Join-Path $installRoot 'python\python.exe'
$powershellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$homeDir = $env:PCDOCTOR_HOME
if (-not $homeDir) { $homeDir = Join-Path $env:LOCALAPPDATA 'PC Doctor' }
$degree = [string][char]0x00B0

# ---------------------------------------------------------------- administrator

# The drive, memory and temperature tests need administrator rights: ask
# Windows once, here, and run the whole window as administrator.
$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $arguments = '-NoProfile -STA -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
    if ($Start) { $arguments += ' -Start' }
    if ($AutoClose) { $arguments += ' -AutoClose' }
    if ($CpuSeconds -ne 300) { $arguments += " -CpuSeconds $CpuSeconds" }
    try {
        Start-Process -FilePath $powershellExe -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden | Out-Null
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            "PC Doctor needs administrator rights to test the drive, the memory and the CPU temperature.`n`nStart it again and choose Yes when Windows asks.",
            'PC Doctor') | Out-Null
    }
    exit 0
}

# One copy at a time. Setup asks a running copy to quit through the event.
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PCDoctorTray', [ref]$createdNew)
if (-not $createdNew) {
    [System.Windows.Forms.MessageBox]::Show('PC Doctor is already open.', 'PC Doctor') | Out-Null
    exit 0
}
$quitEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, 'Local\PCDoctorQuit')

# ---------------------------------------------------------------- the steps

function Test-DiskTestable {
    # The Windows drive has the 8 GB free the drive test needs.
    $letter = 'C'
    if ($env:SystemDrive) { $letter = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    try { return ((New-Object System.IO.DriveInfo $letter).AvailableFreeSpace -ge [int64]8GB) } catch { return $false }
}

function Get-Steps {
    $letter = 'C'
    if ($env:SystemDrive) { $letter = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    $steps = New-Object System.Collections.Generic.List[hashtable]
    $steps.Add(@{ id = 'check'; title = 'Specs, drive health and crash history'; script = 'Collect-PCDoctor.ps1'
            arguments = '-Mode Quick -NoZip -NoTemperatureDriver'; limit = 15 })
    if (Test-DiskTestable) {
        $steps.Add(@{ id = 'disk'; title = "Drive speed test ($($letter):)"; script = 'Test-PCDoctorDisk.ps1'
                arguments = "-Drive $letter -SizeMB 1024 -NoZip"; limit = 45 })
    } else {
        $steps.Add(@{ id = 'disk'; title = "Drive speed test ($($letter):)"; skip = 'Skipped: less than 8 GB free on the drive.' })
    }
    $driver = $(if ($AutoClose) { '-NoTemperatureDriver' } else { '-InstallTemperatureDriver' })
    $steps.Add(@{ id = 'cpu'; title = "CPU stress test ($([int]($CpuSeconds / 60)) minutes)"; script = 'Watch-PCDoctor.ps1'
            arguments = "-LoadTest Cpu -LoadSeconds $CpuSeconds -ExitAfterTest -MaxSeconds $($CpuSeconds + 900) $driver"; limit = 25 })
    $steps.Add(@{ id = 'memory'; title = 'Memory test (about 3 minutes)'; script = 'Test-PCDoctorMemory.ps1'
            arguments = '-Duration Quick -NoZip'; limit = 180 })
    return , $steps.ToArray()
}

$state = @{
    running = $false; stopping = $false; steps = @(); index = -1
    process = $null; started = $null; progressFile = ''; stopFile = ''
    session = ''; report = ''; reportProcess = $null
}

function Get-Specs {
    # One line for the top of the window, read straight from Windows.
    $bits = New-Object System.Collections.Generic.List[string]
    try { $bits.Add(((Get-CimInstance Win32_Processor | Select-Object -First 1).Name).Trim()) } catch { }
    try {
        foreach ($gpu in @(Get-CimInstance Win32_VideoController)) {
            if ($gpu.Name -and $gpu.Name -notmatch 'Basic Display|Remote|Virtual') { $bits.Add($gpu.Name.Trim()) }
        }
    } catch { }
    try {
        $bytes = (Get-CimInstance Win32_PhysicalMemory | Measure-Object -Property Capacity -Sum).Sum
        if ($bytes) { $bits.Add(('{0:0} GB RAM' -f ($bytes / 1GB))) }
    } catch { }
    try {
        foreach ($disk in @(Get-CimInstance Win32_DiskDrive)) {
            if ($disk.Model -and $disk.Size) { $bits.Add(('{0} ({1:0} GB)' -f $disk.Model.Trim(), ($disk.Size / 1e9))) }
        }
    } catch { }
    return ($bits -join '   |   ')
}

# ---------------------------------------------------------------- window

$font = New-Object System.Drawing.Font('Segoe UI', 10)
$form = New-Object System.Windows.Forms.Form
$form.Text = 'PC Doctor'
$form.Font = $font
$form.Size = New-Object System.Drawing.Size(980, 760)
$form.MinimumSize = New-Object System.Drawing.Size(760, 560)
$form.StartPosition = 'CenterScreen'
$form.AutoScaleMode = 'Dpi'
$icon = Join-Path $PSScriptRoot 'pcdoctor.ico'
if (Test-Path -LiteralPath $icon) { try { $form.Icon = New-Object System.Drawing.Icon($icon) } catch { } }

$top = New-Object System.Windows.Forms.Panel
$top.Dock = 'Top'; $top.Height = 92; $top.Padding = New-Object System.Windows.Forms.Padding(14, 10, 14, 6)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'PC Doctor'; $title.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
$title.AutoSize = $true; $title.Location = New-Object System.Drawing.Point(14, 8)

$specs = New-Object System.Windows.Forms.Label
$specs.AutoSize = $false; $specs.Location = New-Object System.Drawing.Point(16, 46)
$specs.Size = New-Object System.Drawing.Size(640, 40); $specs.ForeColor = [System.Drawing.Color]::DimGray
$specs.Anchor = 'Top, Left, Right'
$specs.Text = 'Tests the drive, CPU and memory, checks why the PC crashed, and says which parts to replace or fix. About 15 minutes.'

$startButton = New-Object System.Windows.Forms.Button
$startButton.Text = 'Start'; $startButton.Size = New-Object System.Drawing.Size(130, 40)
$startButton.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$startButton.BackColor = [System.Drawing.Color]::FromArgb(0, 103, 192); $startButton.ForeColor = [System.Drawing.Color]::White
$startButton.FlatStyle = 'Flat'; $startButton.Anchor = 'Top, Right'

$saveButton = New-Object System.Windows.Forms.Button
$saveButton.Text = 'Save report'; $saveButton.Size = New-Object System.Drawing.Size(130, 40)
$saveButton.Anchor = 'Top, Right'; $saveButton.Enabled = $false

$top.Controls.AddRange(@($title, $specs, $startButton, $saveButton))

$list = New-Object System.Windows.Forms.ListView
$list.View = 'Details'; $list.FullRowSelect = $true; $list.HeaderStyle = 'Nonclickable'
$list.Dock = 'Top'; $list.Height = 130
[void]$list.Columns.Add('Test', 330)
[void]$list.Columns.Add('Status', 120)
[void]$list.Columns.Add('Result', 470)

$hud = New-Object System.Windows.Forms.Panel
$hud.Dock = 'Fill'; $hud.Padding = New-Object System.Windows.Forms.Padding(16, 12, 16, 12)
$hud.BackColor = [System.Drawing.Color]::FromArgb(24, 26, 30)

$nowLabel = New-Object System.Windows.Forms.Label
$nowLabel.Dock = 'Top'; $nowLabel.Height = 40; $nowLabel.ForeColor = [System.Drawing.Color]::White
$nowLabel.Font = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
$nowLabel.Text = 'Press Start. Close other programs first: the PC is slow while the tests run.'

$phaseLabel = New-Object System.Windows.Forms.Label
$phaseLabel.Dock = 'Top'; $phaseLabel.Height = 30; $phaseLabel.ForeColor = [System.Drawing.Color]::Silver
$phaseLabel.Font = New-Object System.Drawing.Font('Segoe UI', 11)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Dock = 'Top'; $bar.Height = 18; $bar.Minimum = 0; $bar.Maximum = 100

$liveLabel = New-Object System.Windows.Forms.Label
$liveLabel.Dock = 'Fill'; $liveLabel.ForeColor = [System.Drawing.Color]::FromArgb(120, 220, 160)
$liveLabel.Font = New-Object System.Drawing.Font('Consolas', 20, [System.Drawing.FontStyle]::Bold)
$liveLabel.Padding = New-Object System.Windows.Forms.Padding(0, 16, 0, 0)

$hud.Controls.AddRange(@($liveLabel, $bar, $phaseLabel, $nowLabel))

$browser = New-Object System.Windows.Forms.WebBrowser
$browser.Dock = 'Fill'; $browser.Visible = $false
$browser.ScriptErrorsSuppressed = $true; $browser.IsWebBrowserContextMenuEnabled = $false
$browser.AllowWebBrowserDrop = $false

$form.Controls.Add($browser)
$form.Controls.Add($hud)
$form.Controls.Add($list)
$form.Controls.Add($top)

function Set-ButtonPlaces {
    $startButton.Location = New-Object System.Drawing.Point(($top.ClientSize.Width - 290), 24)
    $saveButton.Location = New-Object System.Drawing.Point(($top.ClientSize.Width - 148), 24)
    $specs.Width = [Math]::Max(200, $top.ClientSize.Width - 320)
}
$form.Add_Resize({ Set-ButtonPlaces })

function Set-Row([int]$Index, [string]$Status, [string]$Result) {
    if ($Status -ne 'Running') {
        try { Add-Content -LiteralPath (Join-Path $state.session 'steps.txt') -Value "$($state.steps[$Index].id): $Status $Result" -Encoding UTF8 } catch { }
        if ($Status -eq 'Problem') { $script:exitCode = 1 }
    }
    $item = $list.Items[$Index]
    $item.SubItems[1].Text = $Status
    if ($null -ne $Result) { $item.SubItems[2].Text = $Result }
    switch -Wildcard ($Status) {
        'Running*' { $item.ForeColor = [System.Drawing.Color]::FromArgb(0, 103, 192) }
        'Done' { $item.ForeColor = [System.Drawing.Color]::FromArgb(27, 122, 58) }
        'Problem' { $item.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30) }
        default { $item.ForeColor = [System.Drawing.Color]::DimGray }
    }
}

# ---------------------------------------------------------------- running a step

function Format-Number($Value, [string]$Format = '{0:0}') {
    if ($null -eq $Value) { return '-' }
    try { return ($Format -f [double]$Value) } catch { return '-' }
}

function Read-Progress {
    if (-not $state.progressFile -or -not (Test-Path -LiteralPath $state.progressFile)) { return $null }
    try { return (Get-Content -LiteralPath $state.progressFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-Value($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Format-Live($Progress) {
    $live = Get-Value $Progress 'live'
    if ($null -eq $live) { return '' }
    switch ([string](Get-Value $Progress 'kind')) {
        'cpu' {
            return ("CPU temp   {0}{1}C`nCPU power  {2} W`nCPU clock  {3} MHz`nErrors     {4}" -f
                (Format-Number (Get-Value $live 'cpu_temp_c')), $degree,
                (Format-Number (Get-Value $live 'cpu_power_w')),
                (Format-Number (Get-Value $live 'cpu_clock_mhz')),
                (Format-Number (Get-Value $live 'errors')))
        }
        'disk' {
            return ("Speed      {0} MB/s`nIOPS       {1}`nErrors     {2}" -f
                (Format-Number (Get-Value $live 'mb_s')), (Format-Number (Get-Value $live 'iops')), (Format-Number (Get-Value $live 'errors')))
        }
        'memory' {
            return ("Pass       {0}`nTested     {1} GB`nSpeed      {2} GB/s`nErrors     {3}" -f
                (Format-Number (Get-Value $live 'pass')), (Format-Number (Get-Value $live 'gb_tested') '{0:0.0}'),
                (Format-Number (Get-Value $live 'gb_s') '{0:0.0}'), (Format-Number (Get-Value $live 'errors')))
        }
        'check' {
            $step = [string](Get-Value $live 'step')
            $words = @{ specs = 'Reading the specs'; safety = 'Checking security settings'; startup = 'Listing startup programs'; events = 'Reading the crash and error history'; disks = 'Reading drive health' }
            if ($words.ContainsKey($step)) { return $words[$step] }
        }
    }
    return ''
}

function Start-NextStep {
    $state.index++
    while ($state.index -lt $state.steps.Count -and $state.steps[$state.index].ContainsKey('skip')) {
        Set-Row $state.index 'Skipped' $state.steps[$state.index].skip
        $state.index++
    }
    if ($state.stopping -or $state.index -ge $state.steps.Count) { Start-Report; return }
    $step = $state.steps[$state.index]
    $jobDir = Join-Path $state.session ('.job-' + $step.id)
    New-Item -ItemType Directory -Path $jobDir -Force | Out-Null
    $state.progressFile = Join-Path $jobDir 'progress.json'
    $state.stopFile = Join-Path $jobDir 'stop'
    $script = Join-Path $collectorDir $step.script
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script + '" ' + $step.arguments +
    ' -OutputDir "' + $state.session + '" -NonInteractive -ProgressJson "' + $state.progressFile + '" -StopFile "' + $state.stopFile + '"'
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $powershellExe
    $info.Arguments = $arguments
    $info.WorkingDirectory = $collectorDir
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    try {
        $state.process = [System.Diagnostics.Process]::Start($info)
    } catch {
        Set-Row $state.index 'Problem' "Did not start: $($_.Exception.Message)"
        $state.process = $null
        Start-NextStep
        return
    }
    $state.started = Get-Date
    Set-Row $state.index 'Running' ''
    $nowLabel.Text = "Step $($state.index + 1) of $($state.steps.Count): $($step.title)"
    $phaseLabel.Text = 'Starting...'
    $liveLabel.Text = ''
    $bar.Value = 0
}

function Complete-Step {
    $progress = Read-Progress
    $outcome = [string](Get-Value $progress 'outcome')
    $message = [string](Get-Value $progress 'message')
    $code = $state.process.ExitCode
    $state.process.Dispose()
    $state.process = $null
    if ($outcome -eq 'stopped' -or $state.stopping) { Set-Row $state.index 'Stopped' $message }
    elseif ($outcome -eq 'error' -or ($code -ne 0 -and $outcome -ne 'ok')) {
        if (-not $message) { $message = "Ended with code $code." }
        Set-Row $state.index 'Problem' $message
    } else {
        $result = ''
        $live = Get-Value $progress 'live'
        switch ($state.steps[$state.index].id) {
            'cpu' { $result = 'Errors: {0}' -f (Format-Number (Get-Value $live 'errors')) }
            'memory' { $result = 'Errors: {0}, {1} GB tested' -f (Format-Number (Get-Value $live 'errors')), (Format-Number (Get-Value $live 'gb_tested') '{0:0.0}') }
            default { $result = $message }
        }
        Set-Row $state.index 'Done' $result
    }
    Start-NextStep
}

function Start-Report {
    $state.running = $false
    $state.progressFile = ''
    $nowLabel.Text = 'Writing the results...'
    $phaseLabel.Text = ''
    $liveLabel.Text = ''
    $bar.Value = 100
    $state.report = Join-Path $state.session 'report.html'
    if (-not (Test-Path -LiteralPath $pythonExe)) {
        $nowLabel.Text = 'Could not write the results: Python is missing from the PC Doctor folder. Reinstall PC Doctor.'
        $script:exitCode = 1
        Reset-Buttons
        return
    }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $pythonExe
    $info.Arguments = '-I -m pcdoctor_analysis.report "' + $state.session + '" --html "' + $state.report + '" --json "' + (Join-Path $state.session 'summary.json') + '"'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardError = $true
    try { $state.reportProcess = [System.Diagnostics.Process]::Start($info) } catch {
        $nowLabel.Text = "Could not write the results: $($_.Exception.Message)"
        $script:exitCode = 1
        Reset-Buttons
    }
}

function Show-Report {
    $process = $state.reportProcess
    $state.reportProcess = $null
    $errors = $process.StandardError.ReadToEnd()
    if ($process.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $state.report)) {
        $nowLabel.Text = 'Could not write the results.'
        $script:exitCode = 1
        try { Set-Content -LiteralPath (Join-Path $state.session 'report-error.txt') -Value $errors -Encoding UTF8 } catch { }
        $phaseLabel.Text = ($errors -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
        Reset-Buttons
        return
    }
    $hud.Visible = $false
    $browser.Visible = $true
    $browser.Navigate([Uri]$state.report)
    $saveButton.Enabled = $true
    Reset-Buttons
}

function Reset-Buttons {
    $startButton.Text = 'Start again'
    $startButton.Enabled = $true
    if ($AutoClose) { $script:autoCloseAt = (Get-Date).AddSeconds(3) }
}

function Start-Diagnosis {
    $state.steps = Get-Steps
    $state.index = -1
    $state.stopping = $false
    $state.running = $true
    $state.session = Join-Path $homeDir ('diagnoses\' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))
    New-Item -ItemType Directory -Path $state.session -Force | Out-Null
    $list.Items.Clear()
    foreach ($step in $state.steps) {
        $item = New-Object System.Windows.Forms.ListViewItem($step.title)
        [void]$item.SubItems.Add('Waiting')
        [void]$item.SubItems.Add('')
        $item.ForeColor = [System.Drawing.Color]::DimGray
        [void]$list.Items.Add($item)
    }
    $browser.Visible = $false
    $hud.Visible = $true
    $saveButton.Enabled = $false
    $startButton.Text = 'Stop'
    Start-NextStep
}

function Stop-Diagnosis {
    if (-not $state.running -or $state.stopping) { return }
    $state.stopping = $true
    $startButton.Enabled = $false
    $phaseLabel.Text = 'Stopping: what was measured so far is kept...'
    if ($state.stopFile) { try { [System.IO.File]::WriteAllText($state.stopFile, 'stop') } catch { } }
}

$startButton.Add_Click({
        if ($state.running) { Stop-Diagnosis } else { Start-Diagnosis }
    })

$saveButton.Add_Click({
        if (-not $state.report -or -not (Test-Path -LiteralPath $state.report)) { return }
        $dialog = New-Object System.Windows.Forms.SaveFileDialog
        $dialog.Filter = 'Web page (*.html)|*.html'
        $dialog.FileName = 'PC Doctor report ' + (Get-Date -Format 'yyyy-MM-dd') + '.html'
        $dialog.InitialDirectory = [Environment]::GetFolderPath('Desktop')
        if ($dialog.ShowDialog($form) -eq 'OK') { Copy-Item -LiteralPath $state.report -Destination $dialog.FileName -Force }
    })

# ---------------------------------------------------------------- the timer

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
        try {
            if ($quitEvent.WaitOne(0)) { $script:quitting = $true; $form.Close(); return }
            if ($script:autoCloseAt -and (Get-Date) -gt $script:autoCloseAt) { $form.Close(); return }
            if ($state.reportProcess -and $state.reportProcess.HasExited) { Show-Report; return }
            if (-not $state.process) { return }
            if ($state.process.HasExited) { Complete-Step; return }
            $progress = Read-Progress
            if ($progress) {
                $phase = [string](Get-Value $progress 'phase')
                $remaining = Get-Value $progress 'remaining_s'
                if ($null -ne $remaining) { $phase += ('   (about {0} min left)' -f [Math]::Max(1, [Math]::Ceiling([double]$remaining / 60))) }
                if (-not $state.stopping) { $phaseLabel.Text = $phase }
                $percent = Get-Value $progress 'percent'
                if ($null -ne $percent) { $bar.Value = [int][Math]::Min(100, [Math]::Max(0, [double]$percent)) }
                $liveLabel.Text = Format-Live $progress
            }
            $limit = $state.steps[$state.index].limit
            if (((Get-Date) - $state.started).TotalMinutes -gt $limit) {
                try { $state.process.Kill() } catch { }
            }
        } catch {
            $phaseLabel.Text = "Problem: $($_.Exception.Message)"
        }
    })

$form.Add_FormClosing({
        param($source, $e)
        if (-not $state.running) { return }
        if (-not $script:quitting) {
            $answer = [System.Windows.Forms.MessageBox]::Show('A test is running. Stop it and close PC Doctor?', 'PC Doctor', 'YesNo')
            if ($answer -ne 'Yes') { $e.Cancel = $true; return }
        }
        # Ask the running test to stop (it removes its temperature driver),
        # then give it 20 seconds before ending it.
        if ($state.stopFile) { try { [System.IO.File]::WriteAllText($state.stopFile, 'stop') } catch { } }
        if ($state.process) {
            if (-not $state.process.WaitForExit(20000)) { try { $state.process.Kill() } catch { } }
        }
    })

$form.Add_Shown({
        Set-ButtonPlaces
        $line = Get-Specs
        if ($line) { $specs.Text = $line }
        $timer.Start()
        if ($Start) { Start-Diagnosis }
    })

$script:quitting = $false
$script:exitCode = 0
$script:autoCloseAt = $null
Set-ButtonPlaces
[System.Windows.Forms.Application]::EnableVisualStyles()
[void]$form.ShowDialog()
$timer.Stop()
$mutex.ReleaseMutex()
if ($AutoClose) {
    if (-not $state.report -or -not (Test-Path -LiteralPath $state.report)) { $script:exitCode = 1 }
    Write-Output "Results: $($state.session)"
    exit $script:exitCode
}
exit 0
