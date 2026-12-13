<#
.SYNOPSIS
    PC Doctor in the notification area: starts the dashboard server in the
    background and puts an icon by the clock to open it, let other PCs in,
    start with Windows, or quit.

.DESCRIPTION
    Part of the portable dashboard (Build-Portable.ps1). Started by
    "PC Doctor.cmd" or a PC Doctor shortcut through start.pyw, so no console
    window shows. Expects the bundle layout:

      <bundle>\python\python.exe, pythonw.exe
      <bundle>\tesseract\tesseract.exe        (optional)
      <bundle>\app\web, app\collector, app\launcher (this script)

    Data, settings and the log live in %LOCALAPPDATA%\PC Doctor, outside the
    bundle, so a new version unzipped elsewhere keeps everything. Put a .env
    there for optional settings (for example ANTHROPIC_API_KEY).

.PARAMETER Background
    Started with Windows: do not open the browser.

.PARAMETER Check
    Start the server, check that it answers, build (but do not show) the tray
    icon and menu, make the shortcuts in a test folder, stop again. Used by CI.
#>
[CmdletBinding()]
param(
    [switch]$Background,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$bundle = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$python = Join-Path $bundle 'python\python.exe'
$pythonw = Join-Path $bundle 'python\pythonw.exe'
$startPyw = Join-Path $PSScriptRoot 'start.pyw'
$iconFile = Join-Path $PSScriptRoot 'pcdoctor.ico'
$tesseractDir = Join-Path $bundle 'tesseract'

$homeDir = $env:PCDOCTOR_HOME
if (-not $homeDir) { $homeDir = Join-Path $env:LOCALAPPDATA 'PC Doctor' }
$dataDir = Join-Path $homeDir 'data'
$settingsFile = Join-Path $homeDir 'launcher.json'
$logFile = Join-Path $homeDir 'server.log'
$pidFile = Join-Path $homeDir 'server.pid'
$urlFile = Join-Path $homeDir 'server.url'   # where it really runs (the port can move)
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null

# ---------------------------------------------------------------- settings

function Read-Settings {
    $defaults = [ordered]@{ lan = $false; port = 8080; shortcutsMade = $false }
    if (Test-Path -LiteralPath $settingsFile) {
        try {
            $saved = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
            foreach ($name in @('lan', 'port', 'shortcutsMade')) {
                if ($null -ne $saved.$name) { $defaults[$name] = $saved.$name }
            }
        } catch { }
    }
    $defaults.port = [int]$defaults.port
    if ($defaults.port -lt 1024 -or $defaults.port -gt 65535) { $defaults.port = 8080 }
    return $defaults
}

function Save-Settings {
    $script:settings | ConvertTo-Json | Set-Content -LiteralPath $settingsFile -Encoding ASCII
}

$script:settings = Read-Settings

# ---------------------------------------------------------------- server

function Test-PortFree([int]$Port, [string]$Address) {
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Parse($Address)), $Port
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) { $listener.Stop() }
    }
}

function Stop-OldServer {
    # A server left behind by a launcher that was killed (not quit). Only one
    # of ours: its command line names pcdoctor_api and this bundle's Python.
    if (-not (Test-Path -LiteralPath $pidFile)) { return }
    $oldId = 0
    [void][int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$oldId)
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    if ($oldId -le 0) { return }
    $old = Get-CimInstance Win32_Process -Filter "ProcessId = $oldId" -ErrorAction SilentlyContinue
    if ($old -and $old.CommandLine -and $old.CommandLine.Contains('pcdoctor_api') -and $old.CommandLine.Contains($bundle)) {
        & taskkill.exe /PID $oldId /T /F 2>&1 | Out-Null
        Start-Sleep -Milliseconds 500
    }
}

function Start-Server {
    Stop-OldServer
    $bind = '127.0.0.1'
    if ($script:settings.lan) { $bind = '0.0.0.0' }
    # The saved port, or the next free one if another program has it.
    $port = $script:settings.port
    foreach ($try in 0..20) {
        if (Test-PortFree -Port ($script:settings.port + $try) -Address $bind) { $port = $script:settings.port + $try; break }
    }
    $script:port = $port
    $script:url = "http://localhost:$port"   # what the browser opens
    # What the launcher itself asks. Not "localhost": Windows tries ::1 first,
    # where the server does not listen, and gives up only after ~2 s.
    $script:direct = "http://127.0.0.1:$port"
    Set-Content -LiteralPath $urlFile -Value $script:url -Encoding ASCII

    if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -gt 5MB) {
        Move-Item -LiteralPath $logFile -Destination "$logFile.old" -Force
    }
    $env:PCDOCTOR_DATA_DIR = $dataDir
    $env:PCDOCTOR_WEB_DIST = Join-Path $bundle 'app\web'
    $env:PCDOCTOR_COLLECTOR_DIR = Join-Path $bundle 'app\collector'
    if ((Test-Path -LiteralPath (Join-Path $tesseractDir 'tesseract.exe')) -and -not $env:PATH.Contains($tesseractDir)) {
        $env:PATH = "$tesseractDir;$env:PATH"   # photo reading finds tesseract.exe on PATH
    }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $env:ComSpec
    # cmd only to send the server's output to the log; /d skips AutoRun.
    $info.Arguments = '/d /c ""' + $python + '" -m pcdoctor_api --host ' + $bind + ' --port ' + $port + ' >> "' + $logFile + '" 2>&1"'
    $info.WorkingDirectory = $homeDir   # so a .env in the PC Doctor folder is read
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $script:server = [System.Diagnostics.Process]::Start($info)
    Set-Content -LiteralPath $pidFile -Value $script:server.Id -Encoding ASCII
    $script:startedAt = Get-Date
    $script:state = 'starting'
}

function Stop-Server {
    if ($script:server -and -not $script:server.HasExited) {
        & taskkill.exe /PID $script:server.Id /T /F 2>&1 | Out-Null
        $script:server.WaitForExit(10000) | Out-Null
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    $script:state = 'stopped'
}

function Test-Health {
    try {
        return ((Invoke-RestMethod -Uri "$script:direct/api/health" -TimeoutSec 3 -UseBasicParsing).status -eq 'ok')
    } catch {
        $script:healthError = $_.Exception.Message
        return $false
    }
}

function Get-SetupCode {
    # The one-time code that proves you are at this PC, until the master
    # account exists.
    try {
        if ((Invoke-RestMethod -Uri "$script:direct/api/auth/status" -TimeoutSec 3 -UseBasicParsing).setup_needed) {
            $codeFile = Join-Path $dataDir 'setup-code.txt'
            if (Test-Path -LiteralPath $codeFile) { return (Get-Content -LiteralPath $codeFile -Raw).Trim() }
        }
    } catch { }
    return $null
}

function Get-LanAddresses {
    try {
        return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
                Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
                ForEach-Object { "http://$($_.IPAddress):$script:port" })
    } catch { return @() }
}

# ---------------------------------------------------------------- shortcuts

function Set-Shortcut([string]$Path, [string]$Arguments) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $pythonw
    $link.Arguments = $Arguments
    $link.WorkingDirectory = $bundle
    $link.IconLocation = "$iconFile,0"
    $link.Description = 'PC Doctor dashboard'
    $link.Save()
}

function Get-ShortcutPaths([string]$Root) {
    if ($Root) {
        return @{ desktop = Join-Path $Root 'Desktop.lnk'; menu = Join-Path $Root 'StartMenu.lnk'; startup = Join-Path $Root 'Startup.lnk' }
    }
    return @{
        desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Doctor.lnk'
        menu    = Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Doctor.lnk'
        startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'PC Doctor.lnk'
    }
}

function Update-Shortcuts([string]$Root) {
    # First start: a desktop and a Start menu shortcut. Later starts: point
    # any that exist at this copy (a new version unzipped somewhere else).
    $paths = Get-ShortcutPaths $Root
    $first = -not $script:settings.shortcutsMade
    foreach ($kind in @('desktop', 'menu')) {
        if ($first -or (Test-Path -LiteralPath $paths[$kind])) { Set-Shortcut $paths[$kind] "`"$startPyw`"" }
    }
    if (Test-Path -LiteralPath $paths.startup) { Set-Shortcut $paths.startup "`"$startPyw`" --background" }
    if ($first -and -not $Root) { $script:settings.shortcutsMade = $true; Save-Settings }
}

# ---------------------------------------------------------------- tray

function Open-Dashboard {
    # Until the master account exists, open the setup page with the code
    # after the "#": the browser never sends that part anywhere, the page
    # fills it in and wipes it from the address, and the code is useless
    # once the account is made.
    $code = Get-SetupCode
    if ($code) { Start-Process "$script:url/#setup-code=$code" } else { Start-Process $script:url }
}

function Show-Balloon([string]$Text, [string]$Kind = 'Info') {
    if ($script:icon -and $script:icon.Visible) {
        $script:icon.ShowBalloonTip(8000, 'PC Doctor', $Text, [System.Windows.Forms.ToolTipIcon]::$Kind)
    }
}

function Set-Tip([string]$Text) {
    # NotifyIcon.Text may not exceed 63 characters.
    if ($Text.Length -gt 63) { $Text = $Text.Substring(0, 63) }
    if ($script:icon) { $script:icon.Text = $Text }
}

function Show-SetupCode {
    $code = Get-SetupCode
    if (-not $code) {
        [System.Windows.Forms.MessageBox]::Show('The master account already exists. Sign in with it.', 'PC Doctor') | Out-Null
        return
    }
    [System.Windows.Forms.Clipboard]::SetText($code)
    [System.Windows.Forms.MessageBox]::Show("Setup code:  $code`n`nIt is copied: paste it in the browser to create your master account. It proves you are at this PC.", 'PC Doctor') | Out-Null
}

function Switch-Lan {
    if (-not $script:settings.lan) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Other PCs and phones on this network will be able to open PC Doctor, download the collector and send photos. Stored runs and the work log still need your sign-in.`n`nIt uses plain HTTP: do this only on a network you trust (home, the shop), never on public Wi-Fi. Windows may ask to allow it through the firewall.`n`nLet them in?",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    }
    $script:settings.lan = -not $script:settings.lan
    Save-Settings
    Stop-Server
    Start-Server
    Update-Menu
    Set-Tip 'PC Doctor - restarting'
}

function Switch-Startup {
    $path = (Get-ShortcutPaths).startup
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    else { Set-Shortcut $path "`"$startPyw`" --background" }
    Update-Menu
}

function Copy-LanAddress {
    $addresses = Get-LanAddresses
    if (-not $addresses) {
        [System.Windows.Forms.MessageBox]::Show('No network address was found. Is this PC connected?', 'PC Doctor') | Out-Null
        return
    }
    [System.Windows.Forms.Clipboard]::SetText($addresses[0])
    [System.Windows.Forms.MessageBox]::Show("Open this on the other PC or phone (copied):`n`n$($addresses -join "`n")", 'PC Doctor') | Out-Null
}

function Exit-Tray {
    $script:timer.Stop()
    Stop-Server
    $script:icon.Visible = $false
    $script:icon.Dispose()
    [System.Windows.Forms.Application]::Exit()
}

function Update-Menu {
    $script:items.lan.Checked = [bool]$script:settings.lan
    $script:items.address.Visible = [bool]$script:settings.lan
    $script:items.startup.Checked = Test-Path -LiteralPath (Get-ShortcutPaths).startup
    $script:items.restart.Visible = ($script:state -eq 'stopped' -or $script:state -eq 'failed')
    $script:items.open.Enabled = ($script:state -eq 'running')
}

function New-Tray {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $script:icon = New-Object System.Windows.Forms.NotifyIcon
    $script:icon.Icon = New-Object System.Drawing.Icon $iconFile
    Set-Tip 'PC Doctor - starting'

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $script:items = @{}
    $script:items.open = $menu.Items.Add('Open PC Doctor')
    $script:items.open.Font = New-Object System.Drawing.Font ($script:items.open.Font, [System.Drawing.FontStyle]::Bold)
    $script:items.open.add_Click({ Open-Dashboard })
    $script:items.code = $menu.Items.Add('Show the setup code')
    $script:items.code.Visible = $false
    $script:items.code.add_Click({ Show-SetupCode })
    $script:items.restart = $menu.Items.Add('Start the server again')
    $script:items.restart.add_Click({ Start-Server; Update-Menu; Set-Tip 'PC Doctor - starting' })
    [void]$menu.Items.Add('-')
    $script:items.lan = $menu.Items.Add('Let other PCs and phones in')
    $script:items.lan.add_Click({ Switch-Lan })
    $script:items.address = $menu.Items.Add('Address for other PCs...')
    $script:items.address.add_Click({ Copy-LanAddress })
    $script:items.startup = $menu.Items.Add('Start with Windows')
    $script:items.startup.add_Click({ Switch-Startup })
    [void]$menu.Items.Add('-')
    $folder = $menu.Items.Add('Open the data folder')
    $folder.add_Click({ Start-Process explorer.exe -ArgumentList "`"$homeDir`"" })
    $log = $menu.Items.Add('Open the log')
    $log.add_Click({ if (Test-Path -LiteralPath $logFile) { Start-Process notepad.exe -ArgumentList "`"$logFile`"" } })
    [void]$menu.Items.Add('-')
    $quit = $menu.Items.Add('Quit PC Doctor')
    $quit.add_Click({ Exit-Tray })
    $script:icon.ContextMenuStrip = $menu
    $script:icon.add_MouseClick({
            if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left -and $script:state -eq 'running') { Open-Dashboard }
        })

    # Watch the server once a second without blocking the menu.
    $script:timer = New-Object System.Windows.Forms.Timer
    $script:timer.Interval = 1000
    $script:timer.add_Tick({ Watch-Server })
    Update-Menu
}

function Watch-Server {
    if ($script:state -eq 'starting') {
        if (Test-Health) {
            $script:state = 'running'
            Set-Tip "PC Doctor - $script:url"
            $code = Get-SetupCode
            $script:items.code.Visible = [bool]$code
            if ($code) { Show-Balloon "First start: your setup code is $code. Right-click this icon for it again." }
            elseif ($script:settings.lan) { Show-Balloon "Running. Other PCs on this network can open it (right-click for the address)." }
            if (-not $Background -and -not $script:openedOnce) { Open-Dashboard }
            $script:openedOnce = $true
            Update-Menu
        } elseif ($script:server.HasExited -or ((Get-Date) - $script:startedAt).TotalSeconds -gt 120) {
            Stop-Server
            $script:state = 'failed'
            Set-Tip 'PC Doctor - did not start'
            Show-Balloon 'PC Doctor did not start. Right-click > Open the log to see why.' 'Error'
            Update-Menu
        }
    } elseif ($script:state -eq 'running' -and $script:server.HasExited) {
        $script:state = 'stopped'
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        Set-Tip 'PC Doctor - stopped'
        Show-Balloon 'The PC Doctor server stopped. Right-click > Start the server again, or Open the log.' 'Warning'
        Update-Menu
    } elseif ($script:state -eq 'running' -and $script:items.code.Visible -and -not (Get-SetupCode)) {
        $script:items.code.Visible = $false   # the master account was just created
    }
}

# ---------------------------------------------------------------- check (CI)

if ($Check) {
    $failures = New-Object System.Collections.Generic.List[string]
    Start-Server
    $began = Get-Date
    $deadline = $began.AddSeconds(180)
    while (-not (Test-Health) -and (Get-Date) -lt $deadline -and -not $script:server.HasExited) { Start-Sleep -Seconds 1 }
    try {
        if (-not (Test-Health)) {
            $failures.Add("the server did not answer after $([int]((Get-Date) - $began).TotalSeconds) s (exited: $($script:server.HasExited); last error: $script:healthError)")
            if (Test-Path -LiteralPath $logFile) { Get-Content -LiteralPath $logFile -Tail 40 | Write-Host }
        } else {
            Write-Host "server answers at $script:direct after $([int]((Get-Date) - $began).TotalSeconds) s"
            if ((Invoke-WebRequest -Uri "$script:direct/get" -UseBasicParsing).Content -notmatch '<title>PC Doctor</title>') { $failures.Add('the dashboard is not served') }
            $zipOut = Join-Path $homeDir 'collector-check.zip'
            Invoke-WebRequest -Uri "$script:direct/api/collector.zip" -OutFile $zipOut -UseBasicParsing
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $names = [System.IO.Compression.ZipFile]::OpenRead($zipOut).Entries | ForEach-Object { $_.FullName }
            if (-not ($names -match 'PCDoctor\.cmd$')) { $failures.Add('the collector download has no PCDoctor.cmd') }
            if (-not ($names -match 'tools/PresentMon-.*\.exe$')) { $failures.Add('the collector download has no PresentMon') }
            if (-not (Get-SetupCode)) { $failures.Add('no setup code on a first start') }
            if (-not $env:PCDOCTOR_DATA_DIR.StartsWith($homeDir)) { $failures.Add('data is not in the PC Doctor folder') }
            if (Test-Path -LiteralPath (Join-Path $tesseractDir 'tesseract.exe')) {
                $found = Get-Command tesseract.exe -ErrorAction SilentlyContinue
                if (-not $found -or -not $found.Source.StartsWith($tesseractDir)) { $failures.Add('the bundled Tesseract is not on the server''s PATH') }
            } else { Write-Host 'Tesseract is not in this bundle' }
        }
        # The tray and the shortcuts, without showing anything.
        New-Tray
        $script:state = 'running'
        Update-Menu
        if ($script:items.Count -lt 6) { $failures.Add('the tray menu was not built') }
        $linkRoot = Join-Path $homeDir 'shortcut-check'
        New-Item -ItemType Directory -Path $linkRoot -Force | Out-Null
        Update-Shortcuts $linkRoot
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $linkRoot 'Desktop.lnk'))
        if ($link.TargetPath -ne $pythonw -or -not $link.Arguments.Contains('start.pyw')) { $failures.Add("the desktop shortcut points at '$($link.TargetPath) $($link.Arguments)'") }
        $script:timer.Dispose()
        $script:icon.Dispose()
    } finally {
        $serverId = $script:server.Id
        Stop-Server
        if (Get-Process -Id $serverId -ErrorAction SilentlyContinue) { $failures.Add('the server was still running after stopping it') }
    }
    if ($failures.Count) { $failures | ForEach-Object { Write-Host "FAIL: $_" -ForegroundColor Red }; exit 1 }
    Write-Host 'Check passed.'
    exit 0
}

# ---------------------------------------------------------------- run

# One launcher per user. A second start just opens the dashboard.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PCDoctorTray', [ref]$created)
if (-not $created) {
    $running = "http://localhost:$($script:settings.port)"
    if (Test-Path -LiteralPath $urlFile) { $running = (Get-Content -LiteralPath $urlFile -Raw).Trim() }
    if (-not $Background -and $running -match '^http://localhost:\d+$') { Start-Process $running }
    exit 0
}
try {
    New-Tray
    try { Update-Shortcuts '' } catch { }
    Start-Server
    $script:icon.Visible = $true
    $script:timer.Start()
    [System.Windows.Forms.Application]::Run()
} catch {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show("PC Doctor could not start:`n`n$($_.Exception.Message)", 'PC Doctor') | Out-Null
} finally {
    Stop-Server
    $mutex.ReleaseMutex()
}
