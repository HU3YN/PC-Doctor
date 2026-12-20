# PC Doctor collector - functions.
#
# READ-ONLY BY DESIGN. Nothing in this file changes a setting, installs
# anything, or runs a fix. It reads hardware and performance facts and writes
# them to a folder. docs/privacy.md lists exactly what is read and what never is.
#
# Works on Windows PowerShell 5.1 (on every Windows 10/11 PC) and PowerShell 7.
# Keep this file plain ASCII: Windows PowerShell 5.1 misreads UTF-8 without a
# byte-order mark, so a single accented character can break the script.

# GitHub Actions and some shells set this to 'Stop' globally. Every risky call
# below has its own try/catch, so one unreadable sensor never ends the run.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$script:CollectorVersion = '1.0.10'
$script:SchemaVersion = 1
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:ForegroundUnavailable = $false

# Column order of sensors.csv. The analyzer reads columns by name.
$script:SensorColumns = @(
    'cpu_temp_c', 'cpu_load_pct', 'cpu_core_max_load_pct', 'cpu_clock_mhz', 'cpu_perf_pct',
    'cpu_power_w', 'gpu_temp_c', 'gpu_hotspot_c', 'gpu_load_pct', 'gpu_clock_mhz',
    'gpu_power_w', 'gpu_fan_rpm', 'gpu_vram_used_pct', 'ram_used_pct'
)

# Windows shell processes that present frames but are never what is tested.
$script:ShellProcesses = @(
    'dwm.exe', 'explorer.exe', 'searchhost.exe', 'searchapp.exe', 'shellexperiencehost.exe',
    'startmenuexperiencehost.exe', 'textinputhost.exe', 'applicationframehost.exe',
    'systemsettings.exe', 'lockapp.exe', 'widgets.exe', 'taskmgr.exe', 'presentmon.exe',
    # The window PC Doctor itself runs in draws too (seen on GitHub's Windows
    # runner, 2026-11-29: WindowsTerminal.exe counted as "a game drawing").
    'windowsterminal.exe', 'openconsole.exe', 'conhost.exe', 'cmd.exe', 'powershell.exe', 'pwsh.exe'
)

# Game launchers, their helpers and overlays: they draw (a store page, an
# overlay) while a game starts or runs, but are never the game being tested.
# On the owner's PC on 2026-12-07 a capture started at the command line
# recorded SocialClubHelper.exe (Rockstar's launcher helper, more GPU time
# than GTA V while it loaded) instead of the game. That one was seen in a real
# capture; the others are the usual process names of those programs.
$script:LauncherProcesses = @(
    'socialclubhelper.exe', 'steam.exe', 'steamwebhelper.exe', 'epicgameslauncher.exe',
    'epicwebhelper.exe', 'eadesktop.exe', 'battle.net.exe', 'upc.exe', 'galaxyclient.exe',
    'discord.exe', 'nvidia overlay.exe', 'gamebar.exe'
)

# Which events are read from the System log. Ids were checked against the
# providers' own definitions on Windows (docs/verified-facts.md).
$script:EventQueries = @(
    @{ Provider = 'Microsoft-Windows-WHEA-Logger'; Ids = $null }
    @{ Provider = 'Microsoft-Windows-Kernel-Power'; Ids = @(41, 86) }
    @{ Provider = 'Microsoft-Windows-WER-SystemErrorReporting'; Ids = @(1000, 1001, 1006, 1019) }
    @{ Provider = 'Microsoft-Windows-MemoryDiagnostics-Results'; Ids = @(1101, 1102, 1201, 1202) }
    @{ Provider = 'Microsoft-Windows-Kernel-Processor-Power'; Ids = @(37) }
    @{ Provider = 'disk'; Ids = @(7, 11, 51, 52, 153) }
    @{ Provider = 'storahci'; Ids = @(129) }
    @{ Provider = 'stornvme'; Ids = @(11, 129) }
    @{ Provider = 'Ntfs'; Ids = @(55) }
    @{ Provider = 'Microsoft-Windows-Ntfs'; Ids = @(55) }
    @{ Provider = 'Display'; Ids = @(4101) }
)

# The only event data fields kept. Anything else in an event is dropped.
$script:EventDataKept = @(
    'BugcheckCode', 'BugcheckParameter1', 'BugcheckParameter2', 'BugcheckParameter3',
    'BugcheckParameter4', 'SleepInProgress', 'PowerButtonTimestamp',
    'LongPowerButtonPressDetected', 'BootAppStatus', 'param1', 'SuspectedDriver'
)

function Get-PCDoctorCollectorVersion { $script:CollectorVersion }

function Get-PCDoctorRevealArguments {
    # The arguments for explorer.exe to open the folder holding a file with
    # that file selected, so the run's zip is ready to drag into a chat or
    # onto the dashboard (convenience, 2026-12-09). $null for a path that is
    # empty, not absolute, or holds a double quote (which would end the
    # argument early; Windows file names cannot contain one).
    param([string]$Path)
    if (-not $Path -or $Path.Contains('"') -or $Path -notmatch '^(?:[A-Za-z]:\\|\\\\)') { return $null }
    return ('/select,"{0}"' -f $Path)
}

function Add-PCDoctorType {
    # Add-Type -TypeDefinition, compiled where only Administrators can write.
    # Windows PowerShell 5.1 compiles with csc.exe through the user's %TEMP%
    # and loads the DLL it writes there; when elevated, a program of the same
    # user running without elevation could swap that DLL before it loads and
    # run as administrator (security review, 2026-12-09; the threat model's
    # "never from the user's Temp"). So, elevated on 5.1, TMP and TEMP point
    # at a new admin-only folder for the compile and are put back after.
    # PowerShell 7 compiles in memory. $ReferencedAssemblies: files or
    # names of assemblies the source needs beyond the defaults. -Optimize:
    # PowerShell 7 builds without it in debug mode, where the JIT does not
    # optimize and the load test ran at a fifth of its speed (2026-12-19);
    # Windows PowerShell 5.1 already builds optimized code.
    param([Parameter(Mandatory)][string]$Source, [string[]]$ReferencedAssemblies = @(), [switch]$Optimize)
    $folder = $null
    $oldTmp = $env:TMP
    $oldTemp = $env:TEMP
    if ($PSVersionTable.PSEdition -ne 'Core' -and (Test-PCDoctorAdmin)) {
        $folder = New-PCDoctorSecureFolder -Prefix 'pcdoctor-cs'
        $env:TMP = $folder
        $env:TEMP = $folder
    }
    try {
        $arguments = @{ TypeDefinition = $Source; ErrorAction = 'Stop' }
        if ($ReferencedAssemblies.Count -gt 0) { $arguments.ReferencedAssemblies = $ReferencedAssemblies }
        if ($Optimize -and $PSVersionTable.PSEdition -eq 'Core') { $arguments.CompilerOptions = @('-optimize+', '-debug-') }
        Add-Type @arguments
    } finally {
        if ($folder) {
            $env:TMP = $oldTmp
            $env:TEMP = $oldTemp
            Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Test-PCDoctorNeverTheGame {
    # A Windows shell process, the console PC Doctor runs in, or a game
    # launcher or overlay: never picked as the program being tested.
    param([string]$Name)
    if (-not $Name) { return $false }
    $lower = $Name.ToLowerInvariant()
    return ($script:ShellProcesses -contains $lower -or $script:LauncherProcesses -contains $lower)
}
function Get-PCDoctorSchemaVersion { $script:SchemaVersion }
function Get-PCDoctorSensorColumns { , $script:SensorColumns }

function Test-PCDoctorAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function ConvertTo-PCDoctorIsoTime {
    # UTC, ISO 8601, to the second. Null in, null out.
    param($Time)
    if ($null -eq $Time) { return $null }
    try { return ([datetime]$Time).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', $script:Invariant) }
    catch { return $null }
}

# Where a file or folder path starts in text: \\?\ or \\.\, a UNC name
# (\\server\share), a drive letter, or a single backslash at the start of a
# word (Ntfs names a file relative to its volume, "\Users\...", or as
# "\Device\HarddiskVolume3\Users\...").
$script:PathStart = '(?:\\\\[?.]\\|\\\\(?=[^\s\\"<>|])|(?<![A-Za-z0-9])[A-Za-z]:[\\/]|(?<![\w\\:])\\(?=[^\s\\"<>|]))'
# A path in double quotes (spaces and all), or one without quotes: up to the
# last backslash on the line, then the last name, then more words if they end
# in a file extension ("Tax 2025.pdf").
$script:PathPattern = '"(?<q>' + $script:PathStart + '[^"\r\n]*)"|(?<u>' + $script:PathStart +
    '(?:[^"<>|\r\n]*\\)?[^\s"<>|]*(?:(?:[ ][^\s"<>|\\]+)*?\.[A-Za-z0-9]{1,8}(?=$|[\s"<>|,;:)]|\.(?:$|\s)))?)'
# Paths that name no person and that the diagnosis reads: a disk
# ("\Device\Harddisk1\DR1", the disk number), a device object
# ("\Device\RaidPort0", "\Device\HarddiskVolume3"), a drive root, a volume or
# physical drive name, and Windows' own System32 folder (driver names).
$script:PathKept = '^(?:\\Device\\Harddisk\d+\\DR\d+|\\Device\\[A-Za-z0-9_{}-]+|[A-Za-z]:\\|\\\\[?.]\\Volume\{[0-9A-Fa-f-]+\}\\?|\\\\\.\\PhysicalDrive\d+|(?:[A-Za-z]:\\Windows|\\SystemRoot)\\System32\\[^\s"<>|;,:*?]*)$'

function Protect-PCDoctorText {
    # Remove anything that could identify a person from text read out of
    # Windows (event messages), and cap its length. Belt and braces: the events
    # collected are hardware events, which should not contain such text at all.
    param([string]$Text, [int]$MaxLength = 600)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    # Long text is cut first, so the path search below stays quick.
    $limit = [Math]::Max(4 * $MaxLength, 2400)
    if ($Text.Length -gt $limit) { $Text = $Text.Substring(0, $limit) }
    # Every file and folder path becomes "<path>": Ntfs event 55 can name the
    # damaged file ("\Users\John\Documents\Tax 2025.pdf") without a drive
    # letter (review 2026-12-15). Only the paths in $script:PathKept stay.
    $builder = New-Object System.Text.StringBuilder
    $last = 0
    foreach ($match in [regex]::Matches($Text, $script:PathPattern)) {
        [void]$builder.Append($Text, $last, $match.Index - $last)
        $quoted = $match.Groups['q'].Success
        if ($quoted) { $value = $match.Groups['q'].Value } else { $value = $match.Groups['u'].Value }
        $tail = ''
        if (-not $quoted -and $value -match '[.,;:)]+$') { $tail = $Matches[0] }
        $core = $value.Substring(0, $value.Length - $tail.Length)
        if ($core -match $script:PathKept -and $core -notlike '*..*') {
            [void]$builder.Append($match.Value)
        } elseif ($quoted) {
            [void]$builder.Append('"<path>"')
        } else {
            [void]$builder.Append('<path>' + $tail)
        }
        $last = $match.Index + $match.Length
    }
    [void]$builder.Append($Text, $last, $Text.Length - $last)
    $clean = $builder.ToString()
    # The whole folder name, spaces included ("C:\Users\John Smith"), with
    # either slash. Review 2026-11-30: stopping at a space left "Smith".
    # "Documents and Settings" is the old name, still a link on Windows 11.
    # (Kept from before the path rule above, which already removes these.)
    $clean = $clean -replace '(?i)([A-Z]:[\\/]+(?:Users|Documents and Settings)[\\/]+)(?!<user>)[^\\/"\r\n]+', '$1<user>'
    $clean = $clean -replace '(?i)(serial\s*(?:number|no\.?)?\s*[:=]\s*)\S+', '$1<removed>'
    if ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 3) {
        $clean = $clean -replace ('(?i)' + [regex]::Escape($env:COMPUTERNAME)), '<computer>'
    }
    if ($env:USERNAME -and $env:USERNAME.Length -ge 3) {
        $clean = $clean -replace ('(?i)\b' + [regex]::Escape($env:USERNAME) + '\b'), '<user>'
    }
    $clean = $clean.Trim()
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength) }
    return $clean
}

function ConvertTo-PCDoctorPrintable {
    # Text from a server, made safe to print: no control characters (an
    # escape sequence could rewrite what the console shows, or set its
    # title), no right-to-left overrides, and a cap on its length.
    param([string]$Text, [int]$MaxLength = 300)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $clean = $Text -replace '[\p{Cc}\u200E\u200F\u202A-\u202E\u2066-\u2069]', ' '
    $clean = ($clean -replace ' {2,}', ' ').Trim()
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength) }
    return $clean
}

function Get-PCDoctorWindowsFolder {
    # The Windows folder as Windows itself reports it. Not %SystemRoot% or
    # %windir%: those are environment variables, which a program running as
    # the user can set for the user's later processes, including this one
    # once it is elevated (security audit, 2026-12-10).
    return [Environment]::GetFolderPath('Windows')
}

function Get-PCDoctorSystemFolder {
    # System32, as Windows reports it (GetSystemDirectory).
    return [Environment]::SystemDirectory
}

function Get-PCDoctorSafePath {
    # The PATH for programs the collector starts as administrator: Windows'
    # own folders, then only those machine PATH entries inside folders that
    # only administrators can change (Windows, Program Files). The user's own
    # PATH entries are left out. A program that looks for a DLL it does not
    # ship searches the PATH last, and a DLL put in a user-writable PATH
    # folder by any program running as the user would then run as
    # administrator (security audit, 2026-12-10).
    param([string]$MachinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine'))
    $windows = Get-PCDoctorWindowsFolder
    $system = Get-PCDoctorSystemFolder
    $entries = New-Object System.Collections.Generic.List[string]
    if (-not $windows -or -not $system) { return '' }
    foreach ($entry in @($system, $windows, (Join-Path $system 'Wbem'), (Join-Path $system 'WindowsPowerShell\v1.0'))) {
        if (-not ($entries -icontains $entry)) { $entries.Add($entry) }
    }
    $trusted = @($windows, [Environment]::GetFolderPath('ProgramFiles'), [Environment]::GetFolderPath('ProgramFilesX86')) |
        Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') + '\' }
    foreach ($raw in @(([string]$MachinePath) -split ';')) {
        $entry = ([Environment]::ExpandEnvironmentVariables($raw.Trim().Trim('"'))).TrimEnd('\')
        if (-not $entry -or $entry.Contains('..') -or $entry -notmatch '^[A-Za-z]:\\') { continue }
        $inside = @($trusted | Where-Object { ($entry + '\').StartsWith($_, [StringComparison]::OrdinalIgnoreCase) })
        if ($inside.Count -eq 0) { continue }
        # Windows\Temp is inside the Windows folder but anyone can add files.
        if (($entry + '\').StartsWith((Join-Path $windows 'Temp\'), [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not ($entries -icontains $entry)) { $entries.Add($entry) }
    }
    return ($entries -join ';')
}

function Invoke-PCDoctorSystemTool {
    # Runs a Windows program from System32 with System32 as its folder, so a
    # DLL it looks for is never found in the folder the collector was started
    # from (Downloads, a USB stick). Output (not errors) is returned.
    param([string]$Name, [string[]]$ArgumentList = @())
    $system = Get-PCDoctorSystemFolder
    if (-not $system) { return $null }
    $path = Join-Path $system $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    Push-Location -LiteralPath $system
    try { return (& $path @ArgumentList 2>$null) } finally { Pop-Location }
}

function Read-PCDoctorAnswer {
    # Read-Host, but only what is typed after the question appears. Keys
    # pressed earlier (an Enter while the PC was being read) wait in the
    # console's input buffer and would otherwise answer at once - an empty
    # answer, so "no" (owner's PC, 2026-12-08: the driver question went by
    # before anything could be typed).
    param([string]$Prompt)
    try { $Host.UI.RawUI.FlushInputBuffer() } catch {
        try { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } } catch { }
    }
    return [string](Read-Host $Prompt)
}

function Write-PCDoctorJson {
    # UTF-8 without a byte-order mark, the same on PowerShell 5.1 and 7.
    param($Object, [string]$Path)
    $json = ConvertTo-Json -InputObject $Object -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-PCDoctorCim {
    # Get-CimInstance that returns nothing instead of failing.
    param([string]$ClassName, [string]$Namespace = 'root/cimv2', [string]$Filter)
    try {
        if ($Filter) {
            return @(Get-CimInstance -ClassName $ClassName -Namespace $Namespace -Filter $Filter -ErrorAction Stop)
        }
        return @(Get-CimInstance -ClassName $ClassName -Namespace $Namespace -ErrorAction Stop)
    } catch { return @() }
}

function Get-PCDoctorTrimmed {
    param($Value)
    if ($null -eq $Value) { return $null }
    $text = ([string]$Value).Trim()
    if ($text.Length -eq 0) { return $null }
    return $text
}

# ------------------------------------------------------------------ specs

function Get-PCDoctorSystemType {
    param($ComputerSystem, $ChassisTypes)
    # Chassis types 8-14, 18, 21, 30-32 are portable machines (SMBIOS).
    $laptopChassis = @(8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32)
    foreach ($type in @($ChassisTypes)) {
        if ($laptopChassis -contains [int]$type) { return 'laptop' }
    }
    $pcType = 0
    if ($ComputerSystem -and $null -ne $ComputerSystem.PCSystemType) { $pcType = [int]$ComputerSystem.PCSystemType }
    switch ($pcType) {
        2 { return 'laptop' }
        4 { return 'server' }
        5 { return 'server' }
        7 { return 'server' }
        default { return 'desktop' }
    }
}

function Get-PCDoctorMemoryType {
    param($SmbiosMemoryType)
    # SMBIOS memory device type codes.
    $names = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 27 = 'LPDDR'; 28 = 'LPDDR2'
        29 = 'LPDDR3'; 30 = 'LPDDR4'; 34 = 'DDR5'; 35 = 'LPDDR5' }
    if ($null -eq $SmbiosMemoryType) { return $null }
    $code = [int]$SmbiosMemoryType
    if ($names.ContainsKey($code)) { return $names[$code] }
    return $null
}

function Get-PCDoctorVramByAdapter {
    # Win32_VideoController.AdapterRAM is a 32-bit number and tops out at 4 GB.
    # The driver's registry key holds the real size.
    $result = @{}
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    try {
        foreach ($sub in @(Get-ChildItem -Path $key -ErrorAction SilentlyContinue)) {
            $props = Get-ItemProperty -Path $sub.PSPath -ErrorAction SilentlyContinue
            if (-not $props -or -not $props.DriverDesc) { continue }
            $size = $props.'HardwareInformation.qwMemorySize'
            if ($null -ne $size -and [int64]$size -gt 0) { $result[[string]$props.DriverDesc] = [int64]$size }
        }
    } catch { }
    return $result
}

function Get-PCDoctorPowerPlan {
    # "Power Scheme GUID: 381b4222-...  (Balanced)". The words are translated on
    # a non-English Windows; the GUID and the brackets are not.
    try {
        $line = (Invoke-PCDoctorSystemTool -Name 'powercfg.exe' -ArgumentList '/getactivescheme' | Out-String)
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*(?:\((.*)\))?') {
            # A plan's name can be typed by anyone (a copied plan named after its owner).
            return @{ guid = $Matches[1].ToLowerInvariant(); name = (Protect-PCDoctorText -Text (Get-PCDoctorTrimmed $Matches[2]) -MaxLength 100) }
        }
    } catch { }
    return @{ guid = $null; name = $null }
}

function Get-PCDoctorBattery {
    $static = Get-PCDoctorCim -ClassName 'BatteryStaticData' -Namespace 'root/wmi'
    $full = Get-PCDoctorCim -ClassName 'BatteryFullChargedCapacity' -Namespace 'root/wmi'
    if ($static.Count -eq 0 -or $full.Count -eq 0) { return $null }
    $design = [int64]$static[0].DesignedCapacity
    $capacity = [int64]$full[0].FullChargedCapacity
    if ($design -le 0) { return $null }
    $cycles = $null
    $cycleData = Get-PCDoctorCim -ClassName 'BatteryCycleCount' -Namespace 'root/wmi'
    if ($cycleData.Count -gt 0 -and [int]$cycleData[0].CycleCount -gt 0) { $cycles = [int]$cycleData[0].CycleCount }
    return [ordered]@{
        design_capacity_mwh      = $design
        full_charge_capacity_mwh = $capacity
        cycle_count              = $cycles
    }
}

function ConvertTo-PCDoctorMemoryModule {
    # One Win32_PhysicalMemory object -> one entry of memory.modules[].
    # SerialNumber is deliberately never read.
    param($Module)
    $capacity = [int64]0
    if ($Module.Capacity) { $capacity = [int64]$Module.Capacity }
    $form = $null
    if ($Module.FormFactor -eq 8) { $form = 'DIMM' } elseif ($Module.FormFactor -eq 12) { $form = 'SODIMM' }
    # BankLabel names the channel on boards where every DeviceLocator reads
    # the same (e.g. "P0 CHANNEL A" on AMD AM5). Scrubbed and capped like
    # any other text read from Windows.
    $bank = (Protect-PCDoctorText -Text ([string]$Module.BankLabel) -MaxLength 40).Trim()
    if ($bank.Length -eq 0) { $bank = $null }
    return [ordered]@{
        slot                 = Get-PCDoctorTrimmed $Module.DeviceLocator
        capacity_bytes       = $capacity
        speed_mhz            = $Module.Speed
        configured_speed_mhz = $Module.ConfiguredClockSpeed
        manufacturer         = Get-PCDoctorTrimmed $Module.Manufacturer
        part_number          = Get-PCDoctorTrimmed $Module.PartNumber
        type                 = Get-PCDoctorMemoryType $Module.SMBIOSMemoryType
        form_factor          = $form
        bank                 = $bank
    }
}

# The display modes Windows offers, read through user32's EnumDisplaySettings:
# a 360 Hz monitor left at 60 Hz shows up as "current 59, offered 360". Only
# mode numbers and the adapter's name are read. C#, because a screen has
# hundreds of modes and a PowerShell loop over P/Invoke is slow.
$script:DisplayModeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class PCDoctorDisplayModes {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2;
        public int dmPanningWidth, dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevicesW(string device, uint index, ref DISPLAY_DEVICE info, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettingsW(string device, int mode, ref DEVMODE info);

    const int ENUM_CURRENT_SETTINGS = -1;
    const int ATTACHED_TO_DESKTOP = 0x1;
    const int MIRRORING_DRIVER = 0x8;
    const uint GET_DEVICE_INTERFACE_NAME = 0x1;

    public class Display {
        public string Adapter;
        public int Width, Height, Refresh, MaxAtResolution, Max;
        public string MonitorInterface;   // matches the monitor's WMI instance; not stored
    }

    static DISPLAY_DEVICE NewDevice() { var d = new DISPLAY_DEVICE(); d.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE)); return d; }
    static DEVMODE NewMode() { var m = new DEVMODE(); m.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return m; }

    public static List<Display> Read() {
        var result = new List<Display>();
        for (uint i = 0; i < 32; i++) {
            var adapter = NewDevice();
            if (!EnumDisplayDevicesW(null, i, ref adapter, 0)) break;
            if ((adapter.StateFlags & ATTACHED_TO_DESKTOP) == 0 || (adapter.StateFlags & MIRRORING_DRIVER) != 0) continue;
            var current = NewMode();
            if (!EnumDisplaySettingsW(adapter.DeviceName, ENUM_CURRENT_SETTINGS, ref current)) continue;
            var display = new Display();
            display.Adapter = adapter.DeviceString;
            display.Width = current.dmPelsWidth;
            display.Height = current.dmPelsHeight;
            display.Refresh = current.dmDisplayFrequency;
            for (int n = 0; n < 4096; n++) {
                var mode = NewMode();
                if (!EnumDisplaySettingsW(adapter.DeviceName, n, ref mode)) break;
                if (mode.dmDisplayFrequency <= 1) continue;   // 0 and 1 mean "the hardware's default"
                if (mode.dmDisplayFrequency > display.Max) display.Max = mode.dmDisplayFrequency;
                if (mode.dmPelsWidth == current.dmPelsWidth && mode.dmPelsHeight == current.dmPelsHeight &&
                    mode.dmDisplayFrequency > display.MaxAtResolution) display.MaxAtResolution = mode.dmDisplayFrequency;
            }
            var monitor = NewDevice();
            if (EnumDisplayDevicesW(adapter.DeviceName, 0, ref monitor, GET_DEVICE_INTERFACE_NAME)) display.MonitorInterface = monitor.DeviceID;
            result.Add(display);
        }
        return result;
    }
}
'@

function ConvertTo-PCDoctorMonitorKey {
    # A monitor's device interface name and its WMI instance name, brought to
    # one form so the two can be matched:
    #   \\?\DISPLAY#GSM5B7F#5&2b8f1c7&0&UID4352#{e6f07b5f-...}  -> DISPLAY\GSM5B7F\5&2B8F1C7&0&UID4352
    #   DISPLAY\GSM5B7F\5&2b8f1c7&0&UID4352_0                   -> DISPLAY\GSM5B7F\5&2B8F1C7&0&UID4352
    param([string]$Name)
    if (-not $Name) { return $null }
    $key = $Name.Trim()
    if ($key -match '^\\\\\?\\(.+?)#\{[0-9A-Fa-f-]+\}$') { $key = $Matches[1] -replace '#', '\' }
    $key = $key -replace '_\d+$', ''
    return $key.ToUpperInvariant()
}

function ConvertFrom-PCDoctorWmiString {
    # WMI gives a monitor's EDID strings as arrays of character codes, padded with zeros.
    param($Codes)
    if ($null -eq $Codes) { return $null }
    $chars = foreach ($code in @($Codes)) { if ([int]$code -gt 0) { [char][int]$code } }
    return Get-PCDoctorTrimmed (-join $chars)
}

function Get-PCDoctorMonitors {
    # Each monitor's model name and the highest refresh rate WMI lists for it
    # (not always complete, see ConvertTo-PCDoctorDisplays), keyed by
    # ConvertTo-PCDoctorMonitorKey. The serial number in the EDID is never read.
    $monitors = @{}
    foreach ($id in (Get-PCDoctorCim -Namespace 'root/wmi' -ClassName 'WmiMonitorID')) {
        $key = ConvertTo-PCDoctorMonitorKey $id.InstanceName
        if (-not $key) { continue }
        $monitors[$key] = [ordered]@{ name = (Protect-PCDoctorText -Text (ConvertFrom-PCDoctorWmiString $id.UserFriendlyName) -MaxLength 64); max_refresh_hz = $null }
    }
    foreach ($modes in (Get-PCDoctorCim -Namespace 'root/wmi' -ClassName 'WmiMonitorListedSupportedSourceModes')) {
        $key = ConvertTo-PCDoctorMonitorKey $modes.InstanceName
        if (-not $key) { continue }
        $best = $null
        foreach ($mode in @($modes.MonitorSourceModes)) {
            if ($mode.VerticalRefreshRateDenominator -gt 0) {
                $hz = [math]::Round([double]$mode.VerticalRefreshRateNumerator / [double]$mode.VerticalRefreshRateDenominator)
                if ($null -eq $best -or $hz -gt $best) { $best = $hz }
            }
        }
        if (-not $monitors.ContainsKey($key)) { $monitors[$key] = [ordered]@{ name = $null; max_refresh_hz = $null } }
        $monitors[$key].max_refresh_hz = $best
    }
    return $monitors
}

function ConvertTo-PCDoctorDisplays {
    # Screens (from EnumDisplaySettings) joined with their monitors (from WMI).
    # With one screen and one monitor they belong together even when the two
    # names cannot be matched.
    param([object[]]$Screens, [hashtable]$Monitors)
    $result = @()
    $screenList = @($Screens | Where-Object { $_ })
    foreach ($screen in $screenList) {
        $monitor = $null
        $key = ConvertTo-PCDoctorMonitorKey $screen.MonitorInterface
        if ($key -and $Monitors -and $Monitors.ContainsKey($key)) { $monitor = $Monitors[$key] }
        elseif ($screenList.Count -eq 1 -and $Monitors -and $Monitors.Count -eq 1) { $monitor = @($Monitors.Values)[0] }
        $max = $(if ($screen.Max -gt 1) { [int]$screen.Max })
        $atResolution = $(if ($screen.MaxAtResolution -gt 1) { [int]$screen.MaxAtResolution })
        # Windows only offers modes the screen accepts. A WMI list whose top
        # rate is below what Windows offers is missing modes (often the high
        # refresh ones in EDID extension blocks), so its number is not kept.
        $listed = $(if ($monitor -and $null -ne $monitor.max_refresh_hz) { [int]$monitor.max_refresh_hz })
        $offered = $max
        if ($null -eq $offered -or ($null -ne $atResolution -and $atResolution -gt $offered)) { $offered = $atResolution }
        if ($null -ne $listed -and $null -ne $offered -and $listed -lt $offered) { $listed = $null }
        $result += [ordered]@{
            adapter                      = Get-PCDoctorTrimmed $screen.Adapter
            resolution                   = $(if ($screen.Width -gt 0 -and $screen.Height -gt 0) { '{0}x{1}' -f $screen.Width, $screen.Height })
            refresh_hz                   = $(if ($screen.Refresh -gt 1) { [int]$screen.Refresh })
            max_refresh_hz_at_resolution = $atResolution
            max_refresh_hz               = $max
            monitor                      = $(if ($monitor) { $monitor.name })
            monitor_max_refresh_hz       = $listed
        }
    }
    # Unrolled on purpose: callers wrap the answer in @(), which keeps an empty
    # or one-screen answer a list.
    return $result
}

function Get-PCDoctorDisplays {
    # Every screen attached to the desktop: what it runs at, and the most
    # Windows and the monitor offer. Empty when Windows answers nothing.
    $screens = @()
    try {
        if (-not ('PCDoctorDisplayModes' -as [type])) { Add-PCDoctorType -Source $script:DisplayModeSource }
        $screens = @([PCDoctorDisplayModes]::Read())
    } catch { return @() }
    return (ConvertTo-PCDoctorDisplays -Screens $screens -Monitors (Get-PCDoctorMonitors))
}

# Device classes whose names come from the hardware or its driver. Other
# classes (Bluetooth, audio endpoints, phones, printers, input devices) can
# carry a name a person gave them ("Sam's headphones"), so for those only
# the class and the problem code are kept.
$script:DeviceNameClasses = @(
    'Display', 'System', 'USB', 'SCSIAdapter', 'HDC', 'DiskDrive', 'Processor',
    'Net', 'Firmware', 'SecurityDevices', 'Monitor', 'Ports', 'Battery', 'SmartCardReader'
)

function Get-PCDoctorDeviceProblems {
    # Devices Device Manager shows with a problem (a yellow or grey mark), as
    # name, class and Windows' problem code. $null when the list could not be
    # read, so the analysis says "not checked" rather than "no problems".
    try {
        $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction Stop)
    } catch { return $null }
    $found = @()
    foreach ($device in $devices) {
        $class = Get-PCDoctorTrimmed $device.PNPClass
        $name = $null
        if ($class -and ($script:DeviceNameClasses -contains $class)) {
            $name = Protect-PCDoctorText -Text ([string]$device.Name) -MaxLength 120
        }
        $found += [ordered]@{
            name         = $name
            class        = $class
            problem_code = [int]$device.ConfigManagerErrorCode
        }
        if ($found.Count -ge 50) { break }
    }
    return , @($found)
}

function Get-PCDoctorRestartPending {
    # Whether Windows is waiting for a restart to finish installing updates or
    # components: the keys Windows Update and Component Based Servicing create
    # for that, and remove after the restart. $true / $false; $null when the
    # registry cannot be read. Reading these keys needs no administrator rights.
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    )
    try {
        foreach ($key in $keys) {
            if (Test-Path -LiteralPath $key -ErrorAction Stop) { return $true }
        }
        return $false
    } catch { return $null }
}

function Get-PCDoctorPageFile {
    # Whether Windows has a page file, and how big. File paths are not kept.
    # $null when the list cannot be read.
    param($ComputerSystem)
    try {
        $files = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
    } catch { return $null }
    $sizes = @($files | ForEach-Object { Get-PCDoctorNumberOrNull $_.AllocatedBaseSize } | Where-Object { $null -ne $_ })
    $automatic = $null
    if ($ComputerSystem -and $null -ne $ComputerSystem.AutomaticManagedPagefile) {
        $automatic = [bool]$ComputerSystem.AutomaticManagedPagefile
    }
    return [ordered]@{
        automatic = $automatic
        files     = $files.Count
        total_mb  = $(if ($sizes.Count) { [int64](($sizes | Measure-Object -Sum).Sum) } else { $null })
    }
}

function Get-PCDoctorSpecs {
    # The parts in the PC and the Windows version. Deliberately NOT collected:
    # computer name, user names, serial numbers, MAC or IP addresses.
    $os = (Get-PCDoctorCim -ClassName 'Win32_OperatingSystem') | Select-Object -First 1
    $system = (Get-PCDoctorCim -ClassName 'Win32_ComputerSystem') | Select-Object -First 1
    $enclosure = (Get-PCDoctorCim -ClassName 'Win32_SystemEnclosure') | Select-Object -First 1
    $board = (Get-PCDoctorCim -ClassName 'Win32_BaseBoard') | Select-Object -First 1
    $bios = (Get-PCDoctorCim -ClassName 'Win32_BIOS') | Select-Object -First 1

    $osInfo = $null
    if ($os) {
        $uptime = $null
        if ($os.LastBootUpTime) { $uptime = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) }
        $osInfo = [ordered]@{
            caption      = Get-PCDoctorTrimmed $os.Caption
            version      = Get-PCDoctorTrimmed $os.Version
            build        = Get-PCDoctorTrimmed $os.BuildNumber
            architecture = Get-PCDoctorTrimmed $os.OSArchitecture
            last_boot    = ConvertTo-PCDoctorIsoTime $os.LastBootUpTime
            uptime_hours = $uptime
        }
    }

    $chassis = @()
    if ($enclosure -and $enclosure.ChassisTypes) { $chassis = @($enclosure.ChassisTypes) }
    $systemInfo = [ordered]@{
        manufacturer = $(if ($system) { Get-PCDoctorTrimmed $system.Manufacturer })
        model        = $(if ($system) { Get-PCDoctorTrimmed $system.Model })
        type         = Get-PCDoctorSystemType -ComputerSystem $system -ChassisTypes $chassis
    }

    $cpus = @()
    foreach ($cpu in (Get-PCDoctorCim -ClassName 'Win32_Processor')) {
        $cpus += [ordered]@{
            name          = Get-PCDoctorTrimmed $cpu.Name
            manufacturer  = Get-PCDoctorTrimmed $cpu.Manufacturer
            cores         = $cpu.NumberOfCores
            threads       = $cpu.NumberOfLogicalProcessors
            max_clock_mhz = $cpu.MaxClockSpeed
        }
    }

    $vram = Get-PCDoctorVramByAdapter
    $gpus = @()
    foreach ($gpu in (Get-PCDoctorCim -ClassName 'Win32_VideoController')) {
        $name = Get-PCDoctorTrimmed $gpu.Name
        if (-not $name) { continue }
        $memory = $null
        if ($vram.ContainsKey($name)) { $memory = $vram[$name] }
        elseif ($gpu.AdapterRAM) { $memory = [int64]$gpu.AdapterRAM }
        $resolution = $null
        if ($gpu.CurrentHorizontalResolution -and $gpu.CurrentVerticalResolution) {
            $resolution = '{0}x{1}' -f $gpu.CurrentHorizontalResolution, $gpu.CurrentVerticalResolution
        }
        $gpus += [ordered]@{
            name           = $name
            driver_version = Get-PCDoctorTrimmed $gpu.DriverVersion
            driver_date    = ConvertTo-PCDoctorIsoTime $gpu.DriverDate
            vram_bytes     = $memory
            resolution     = $resolution
            refresh_hz     = $gpu.CurrentRefreshRate
        }
    }

    $modules = @()
    $totalMemory = [int64]0
    foreach ($stick in (Get-PCDoctorCim -ClassName 'Win32_PhysicalMemory')) {
        $module = ConvertTo-PCDoctorMemoryModule -Module $stick
        $totalMemory += $module['capacity_bytes']
        $modules += $module
    }
    if ($totalMemory -le 0 -and $system -and $system.TotalPhysicalMemory) { $totalMemory = [int64]$system.TotalPhysicalMemory }
    $slots = 0
    foreach ($array in (Get-PCDoctorCim -ClassName 'Win32_PhysicalMemoryArray')) {
        if ($array.MemoryDevices) { $slots += [int]$array.MemoryDevices }
    }

    $plan = Get-PCDoctorPowerPlan
    return [ordered]@{
        os              = $osInfo
        system          = $systemInfo
        cpu             = @($cpus)
        gpu             = @($gpus)
        displays        = @(Get-PCDoctorDisplays)
        memory          = [ordered]@{
            total_bytes = $totalMemory
            slots_total = $(if ($slots -gt 0) { $slots } else { $null })
            modules     = @($modules)
        }
        motherboard     = [ordered]@{
            manufacturer = $(if ($board) { Get-PCDoctorTrimmed $board.Manufacturer })
            product      = $(if ($board) { Get-PCDoctorTrimmed $board.Product })
            version      = $(if ($board) { Get-PCDoctorTrimmed $board.Version })
        }
        bios            = [ordered]@{
            vendor       = $(if ($bios) { Get-PCDoctorTrimmed $bios.Manufacturer })
            version      = $(if ($bios) { Get-PCDoctorTrimmed $bios.SMBIOSBIOSVersion })
            release_date = $(if ($bios) { ConvertTo-PCDoctorIsoTime $bios.ReleaseDate })
        }
        power_plan      = $plan.name
        power_plan_guid = $plan.guid
        battery         = Get-PCDoctorBattery
        device_problems = Get-PCDoctorDeviceProblems
        page_file       = Get-PCDoctorPageFile -ComputerSystem $system
        restart_pending = Get-PCDoctorRestartPending
    }
}

# ------------------------------------------------------------ repair safety
# What a technician must know before touching the PC (docs/run-format.md
# specs.json safety): drive encryption, the TPM, Secure Boot, the firmware
# type, Windows activation, System Restore and free space on the Windows
# drive. Read-only and quick. Several of these need administrator rights for
# the full answer; without them each part falls back to what a normal user
# can read, or to $null ("not read"). Deliberately NOT collected: BitLocker
# recovery keys or their IDs, volume IDs, product keys, the account that
# signs in.

$script:FirmwareTypeSource = @'
using System;
using System.Runtime.InteropServices;

public static class PCDoctorFirmwareType {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFirmwareType(out int firmwareType);

    // 1 = legacy BIOS, 2 = UEFI, 0 = unknown.
    public static int Read() {
        int value;
        if (!GetFirmwareType(out value)) { return 0; }
        return value;
    }
}
'@

function ConvertTo-PCDoctorFirmwareName {
    # GetFirmwareType's number as a word: 1 legacy, 2 uefi, else $null.
    param($Value)
    switch ([string]$Value) {
        '1' { return 'legacy' }
        '2' { return 'uefi' }
        default { return $null }
    }
}

function Get-PCDoctorFirmwareType {
    try {
        if (-not ('PCDoctorFirmwareType' -as [type])) { Add-PCDoctorType -Source $script:FirmwareTypeSource }
        return (ConvertTo-PCDoctorFirmwareName ([PCDoctorFirmwareType]::Read()))
    } catch { return $null }
}

function Get-PCDoctorRegistryValue {
    # One registry value, or $null when the key or the value is missing or
    # cannot be read.
    param([string]$Key, [string]$Name)
    try {
        $item = Get-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction Stop
        return $item.$Name
    } catch { return $null }
}

function Get-PCDoctorSecureBoot {
    # Windows' own Secure Boot flag (readable without administrator rights,
    # unlike Confirm-SecureBootUEFI). Legacy BIOS has no Secure Boot.
    param([string]$Firmware)
    if ($Firmware -eq 'legacy') { return $false }
    $value = Get-PCDoctorRegistryValue -Key 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -Name 'UEFISecureBootEnabled'
    if ($null -eq $value) { return $null }
    try { return ([int]$value -eq 1) } catch { return $null }
}

# Win32_EncryptableVolume ConversionStatus as a word.
$script:BitLockerConversion = @{
    0 = 'decrypted'; 1 = 'encrypted'; 2 = 'encrypting'; 3 = 'decrypting'
    4 = 'encryption_paused'; 5 = 'decryption_paused'
}

function ConvertTo-PCDoctorBitLockerDrive {
    # One drive from Win32_EncryptableVolume (administrator rights): its
    # letter, whether it holds Windows, whether it is encrypted and whether
    # BitLocker protection is on, suspended (encrypted, but the key is in the
    # clear until it is resumed) or off. Volume IDs are not kept.
    param($Volume, $ConversionStatus, $Percent)
    $letter = Get-PCDoctorTrimmed $Volume.DriveLetter
    if (-not $letter -or $letter -notmatch '^[A-Za-z]:$') { return $null }
    $conversion = $null
    if ($null -ne $ConversionStatus) {
        try { $conversion = $script:BitLockerConversion[[int]$ConversionStatus] } catch { $conversion = $null }
    }
    $encrypted = $null
    if ($conversion) { $encrypted = ($conversion -ne 'decrypted') }
    $protection = $null
    switch ([string]$Volume.ProtectionStatus) {
        '1' { $protection = 'on' }
        '2' {
            # Locked: Windows cannot read how far a locked drive is
            # encrypted, but a locked drive is encrypted and needs its key.
            $protection = 'locked'
            if ($null -eq $encrypted) { $encrypted = $true }
        }
        '0' {
            if ($encrypted -eq $true) { $protection = 'suspended' }
            elseif ($encrypted -eq $false) { $protection = 'off' }
        }
    }
    $system = $null
    if ($null -ne $Volume.VolumeType) { $system = ([string]$Volume.VolumeType -eq '0') }
    $percentValue = $null
    if ($null -ne $Percent) {
        try { $percentValue = [int]$Percent } catch { $percentValue = $null }
        if ($null -ne $percentValue -and ($percentValue -lt 0 -or $percentValue -gt 100)) { $percentValue = $null }
    }
    return [ordered]@{
        drive             = $letter.ToUpperInvariant()
        system            = $system
        encrypted         = $encrypted
        protection        = $protection
        conversion        = $conversion
        percent_encrypted = $percentValue
    }
}

function ConvertFrom-PCDoctorBitLockerShellValue {
    # Explorer's "BitLocker protection" property of a drive (readable without
    # administrator rights): 1 on, 2 off, 3 encrypting, 4 decrypting,
    # 5 suspended, 6 on and locked, 8 encrypted but waiting for activation
    # (the key still in the clear). Empty or anything else: $null, not
    # "off", since a wrong "off" is the costly mistake.
    param($Value, [string]$Drive)
    if ($Drive -notmatch '^[A-Za-z]:$') { return $null }
    $encrypted = $null
    $protection = $null
    $conversion = $null
    switch ([string]$Value) {
        '1' { $encrypted = $true; $protection = 'on'; $conversion = 'encrypted' }
        '2' { $encrypted = $false; $protection = 'off'; $conversion = 'decrypted' }
        '3' { $encrypted = $true; $protection = 'on'; $conversion = 'encrypting' }
        '4' { $encrypted = $true; $protection = 'off'; $conversion = 'decrypting' }
        '5' { $encrypted = $true; $protection = 'suspended'; $conversion = 'encrypted' }
        '6' { $encrypted = $true; $protection = 'locked'; $conversion = 'encrypted' }
        '8' { $encrypted = $true; $protection = 'suspended'; $conversion = 'encrypted' }
    }
    return [ordered]@{
        drive             = $Drive.ToUpperInvariant()
        system            = $null
        encrypted         = $encrypted
        protection        = $protection
        conversion        = $conversion
        percent_encrypted = $null
    }
}

function Get-PCDoctorBitLocker {
    # Encryption per fixed drive. With administrator rights from
    # Win32_EncryptableVolume; without, from Explorer's property. $null when
    # neither could be read.
    $drives = New-Object System.Collections.Generic.List[object]
    try {
        $volumes = @(Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' -ClassName 'Win32_EncryptableVolume' -ErrorAction Stop)
        foreach ($volume in $volumes) {
            # 0 holds Windows, 1 a fixed data drive; 2 is removable (left out).
            if ($null -ne $volume.VolumeType -and [string]$volume.VolumeType -eq '2') { continue }
            $status = $volume.ConversionStatus
            $percent = $null
            try {
                $reply = Invoke-CimMethod -InputObject $volume -MethodName 'GetConversionStatus' -ErrorAction Stop
                if ($reply -and [string]$reply.ReturnValue -eq '0') {
                    $status = $reply.ConversionStatus
                    $percent = $reply.EncryptionPercentage
                }
            } catch { }
            $drive = ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus $status -Percent $percent
            if ($drive) { $drives.Add($drive) }
            if ($drives.Count -ge 26) { break }
        }
        $system = $env:SystemDrive
        foreach ($drive in $drives) {
            if ($null -eq $drive['system'] -and $system) { $drive['system'] = ($drive['drive'] -eq $system.ToUpperInvariant()) }
        }
        return [ordered]@{ source = 'wmi'; drives = $drives.ToArray() }
    } catch { }
    try {
        $shell = New-Object -ComObject Shell.Application
        $fixed = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction Stop)
        $system = [string]$env:SystemDrive
        foreach ($disk in $fixed) {
            $letter = Get-PCDoctorTrimmed $disk.DeviceID
            if (-not $letter -or $letter -notmatch '^[A-Za-z]:$') { continue }
            $value = $null
            try { $value = $shell.NameSpace($letter + '\').Self.ExtendedProperty('System.Volume.BitLockerProtection') } catch { $value = $null }
            $drive = ConvertFrom-PCDoctorBitLockerShellValue -Value $value -Drive $letter
            if (-not $drive) { continue }
            $drive['system'] = ($drive['drive'] -eq $system.ToUpperInvariant())
            $drives.Add($drive)
            if ($drives.Count -ge 26) { break }
        }
        return [ordered]@{ source = 'shell'; drives = $drives.ToArray() }
    } catch { return $null }
}

function ConvertTo-PCDoctorTpmVersion {
    # "2.0, 0, 1.38" (Win32_Tpm SpecVersion) or "Trusted Platform Module 2.0"
    # (Device Manager) -> "2.0". Anything else -> $null.
    param($Text)
    if ($null -eq $Text) { return $null }
    $match = [regex]::Match([string]$Text, '(?<![\d.])(1\.2|2\.0)(?![\d])')
    if ($match.Success) { return $match.Groups[1].Value }
    return $null
}

function ConvertTo-PCDoctorTpm {
    # Win32_Tpm (administrator rights): present, ready (on, activated and
    # owned, as Windows needs it for BitLocker) and the version. Maker IDs
    # and keys are not kept.
    param($Tpm)
    if ($null -eq $Tpm) {
        return [ordered]@{ present = $false; ready = $false; version = $null; source = 'wmi' }
    }
    $flags = @($Tpm.IsEnabled_InitialValue, $Tpm.IsActivated_InitialValue, $Tpm.IsOwned_InitialValue)
    $ready = $null
    if (@($flags | Where-Object { $null -eq $_ }).Count -eq 0) {
        $ready = (@($flags | Where-Object { -not [bool]$_ }).Count -eq 0)
    }
    return [ordered]@{
        present = $true
        ready   = $ready
        version = ConvertTo-PCDoctorTpmVersion $Tpm.SpecVersion
        source  = 'wmi'
    }
}

function Get-PCDoctorTpm {
    # The TPM, from Win32_Tpm as administrator; without, whether Device
    # Manager lists one (and its version from the name), readiness unknown.
    try {
        $tpm = @(Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftTpm' -ClassName 'Win32_Tpm' -ErrorAction Stop) | Select-Object -First 1
        return (ConvertTo-PCDoctorTpm -Tpm $tpm)
    } catch { }
    try {
        $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass = 'SecurityDevices'" -ErrorAction Stop)
        $found = @($devices | Where-Object { [string]$_.Name -match 'Trusted Platform Module' })
        if ($found.Count -eq 0) {
            return [ordered]@{ present = $false; ready = $null; version = $null; source = 'devices' }
        }
        return [ordered]@{
            present = $true
            ready   = $null
            version = ConvertTo-PCDoctorTpmVersion $found[0].Name
            source  = 'devices'
        }
    } catch { return $null }
}

function ConvertTo-PCDoctorActivation {
    # SoftwareLicensingProduct LicenseStatus for Windows: 0 unlicensed,
    # 1 licensed, 2 initial grace, 3 extra grace (hardware changed),
    # 4 non-genuine grace, 5 notification (not activated), 6 extended grace.
    param($LicenseStatus, $GraceMinutes, [string]$Edition)
    $code = $null
    if ($null -ne $LicenseStatus) {
        try { $code = [int]$LicenseStatus } catch { $code = $null }
    }
    $status = switch ($code) {
        0 { 'unlicensed' }
        1 { 'licensed' }
        2 { 'grace' }
        3 { 'grace' }
        4 { 'non_genuine' }
        5 { 'notification' }
        6 { 'grace' }
        default { $null }
    }
    $days = $null
    if ($status -eq 'grace' -and $null -ne $GraceMinutes) {
        try {
            $minutes = [double]$GraceMinutes
            if ($minutes -ge 0) { $days = [math]::Round($minutes / 1440.0, 1) }
        } catch { $days = $null }
    }
    return [ordered]@{
        status         = $status
        license_status = $(if ($null -ne $status) { $code } else { $null })
        grace_days     = $days
        edition        = Get-PCDoctorTrimmed $Edition
    }
}

function Get-PCDoctorActivation {
    # Whether Windows is activated. Only the status and the grace period are
    # read: never the product key or any part of it.
    $edition = Get-PCDoctorRegistryValue -Key 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'EditionID'
    if ($null -ne $edition) { $edition = Protect-PCDoctorText -Text ([string]$edition) -MaxLength 60 }
    try {
        $filter = "ApplicationID = '55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL"
        $products = @(Get-CimInstance -ClassName SoftwareLicensingProduct -Filter $filter -Property 'LicenseStatus', 'GracePeriodRemaining' -OperationTimeoutSec 30 -ErrorAction Stop)
    } catch {
        return (ConvertTo-PCDoctorActivation -LicenseStatus $null -GraceMinutes $null -Edition $edition)
    }
    if ($products.Count -eq 0) {
        # No Windows licence with a key installed at all.
        return (ConvertTo-PCDoctorActivation -LicenseStatus 0 -GraceMinutes $null -Edition $edition)
    }
    # More than one: the licensed one counts.
    $best = @($products | Sort-Object -Property @{ Expression = { if ([string]$_.LicenseStatus -eq '1') { 0 } else { 1 } } }) | Select-Object -First 1
    return (ConvertTo-PCDoctorActivation -LicenseStatus $best.LicenseStatus -GraceMinutes $best.GracePeriodRemaining -Edition $edition)
}

function ConvertFrom-PCDoctorWmiDate {
    # A WMI date string ("20261210143005.123456-060": local time and its
    # offset from UTC in minutes) -> [datetime] in UTC, or $null.
    param($Text)
    if ($null -eq $Text) { return $null }
    if ($Text -is [datetime]) { return $Text.ToUniversalTime() }
    $match = [regex]::Match([string]$Text, '^(\d{14})(?:\.\d{1,6})?([+-])(\d{1,4})$')
    if (-not $match.Success) { return $null }
    $local = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::None
    if (-not [datetime]::TryParseExact($match.Groups[1].Value, 'yyyyMMddHHmmss', $script:Invariant, $styles, [ref]$local)) { return $null }
    $offset = [int]$match.Groups[3].Value
    if ($match.Groups[2].Value -eq '-') { $offset = -$offset }
    return [datetime]::SpecifyKind($local.AddMinutes(-$offset), [System.DateTimeKind]::Utc)
}

function ConvertTo-PCDoctorRestorePoints {
    # The restore points' creation times -> how many and the newest, with
    # its age in days at $Now. Descriptions are not kept (an installer or a
    # person may have named one).
    param($Points, [datetime]$Now)
    $times = @()
    foreach ($point in @($Points)) {
        if ($null -eq $point) { continue }
        $time = ConvertFrom-PCDoctorWmiDate $point.CreationTime
        if ($null -ne $time) { $times += $time }
    }
    $newest = $null
    $age = $null
    if ($times.Count -gt 0) {
        $newest = ($times | Sort-Object -Descending | Select-Object -First 1)
        $age = [math]::Round(($Now.ToUniversalTime() - $newest).TotalDays, 1)
        if ($age -lt 0) { $age = 0.0 }
    }
    return [ordered]@{
        restore_points       = @($Points | Where-Object { $null -ne $_ }).Count
        newest_restore_point = ConvertTo-PCDoctorIsoTime $newest
        newest_age_days      = $age
    }
}

function Get-PCDoctorSystemRestore {
    # Whether System Restore (system protection) is on, from Windows' own
    # flag (readable without administrator rights; on when it is on for at
    # least one drive, which in practice is C:), or off by policy. The
    # restore points themselves need administrator rights.
    $enabled = $null
    $interval = Get-PCDoctorRegistryValue -Key 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'RPSessionInterval'
    if ($null -ne $interval) {
        try { $enabled = ([int]$interval -ne 0) } catch { $enabled = $null }
    }
    $policy = Get-PCDoctorRegistryValue -Key 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore' -Name 'DisableSR'
    if ($null -ne $policy) {
        try { if ([int]$policy -eq 1) { $enabled = $false } } catch { }
    }
    $body = [ordered]@{
        enabled              = $enabled
        points_read          = $false
        restore_points       = $null
        newest_restore_point = $null
        newest_age_days      = $null
    }
    try {
        $points = @(Get-CimInstance -Namespace 'root/default' -ClassName 'SystemRestore' -ErrorAction Stop)
        $read = ConvertTo-PCDoctorRestorePoints -Points $points -Now (Get-Date)
        $body['points_read'] = $true
        foreach ($key in @($read.Keys)) { $body[$key] = $read[$key] }
    } catch { }
    return $body
}

function Get-PCDoctorSystemDriveSpace {
    # Free space on the Windows drive (C:): updates, restore points and a
    # repair all need room.
    $letter = [string]$env:SystemDrive
    if ($letter -notmatch '^[A-Za-z]:$') { return $null }
    $disk = (Get-PCDoctorCim -ClassName 'Win32_LogicalDisk' -Filter ("DeviceID = '{0}'" -f $letter)) | Select-Object -First 1
    if (-not $disk) { return $null }
    return [ordered]@{
        drive      = $letter.ToUpperInvariant()
        free_bytes = Get-PCDoctorNumberOrNull $disk.FreeSpace
        size_bytes = Get-PCDoctorNumberOrNull $disk.Size
    }
}

function Format-PCDoctorSafetyLines {
    # What the technician should know before starting, for the console at the
    # end of the specs step: encrypted drives (have the recovery key) and
    # Windows not activated. Empty when there is nothing to say.
    param($Safety)
    $lines = @()
    if ($null -eq $Safety) { return , $lines }
    $locked = @()
    $bitlocker = $Safety['bitlocker']
    if ($bitlocker -and $bitlocker['drives']) {
        foreach ($drive in @($bitlocker['drives'])) {
            if ($drive -and $drive['encrypted'] -eq $true -and $drive['protection'] -ne 'off') { $locked += [string]$drive['drive'] }
        }
    }
    if ($locked.Count -gt 0) {
        $lines += ('BitLocker is on for {0}. Make sure the customer has the recovery key before a BIOS update or a motherboard, TPM or drive change.' -f ($locked -join ', '))
    }
    $activation = $Safety['activation']
    if ($activation -and @('unlicensed', 'notification', 'non_genuine') -contains $activation['status']) {
        $lines += 'Windows is not activated. Tell the customer before you start.'
    }
    return , $lines
}

function Get-PCDoctorSafety {
    # specs.json "safety": each part read on its own, so one that fails
    # leaves the others.
    $firmware = Get-PCDoctorFirmwareType
    return [ordered]@{
        elevated       = [bool](Test-PCDoctorAdmin)
        bitlocker      = Get-PCDoctorBitLocker
        tpm            = Get-PCDoctorTpm
        firmware       = $firmware
        secure_boot    = Get-PCDoctorSecureBoot -Firmware $firmware
        activation     = Get-PCDoctorActivation
        system_restore = Get-PCDoctorSystemRestore
        system_drive   = Get-PCDoctorSystemDriveSpace
    }
}

# ----------------------------------------------------------------- events

function Get-PCDoctorLevelName {
    # By number, so it is the same on every language of Windows.
    param($Level)
    switch ([int]$Level) {
        1 { 'Critical' }
        2 { 'Error' }
        3 { 'Warning' }
        default { 'Information' }
    }
}

function ConvertTo-PCDoctorEvent {
    # One event log record -> the small object that is saved.
    param($Record)
    $data = @{}
    try {
        $xml = [xml]$Record.ToXml()
        foreach ($item in @($xml.Event.EventData.Data)) {
            if ($null -eq $item) { continue }
            $name = $null
            try { $name = $item.Name } catch { }
            if ($name -and ($script:EventDataKept -contains $name)) {
                $data[[string]$name] = Protect-PCDoctorText -Text ([string]$item.'#text') -MaxLength 200
            }
        }
    } catch { }
    $message = ''
    try { $message = Protect-PCDoctorText -Text ([string]$Record.Message) } catch { }
    return [ordered]@{
        time     = ConvertTo-PCDoctorIsoTime $Record.TimeCreated
        provider = [string]$Record.ProviderName
        id       = [int]$Record.Id
        level    = Get-PCDoctorLevelName $Record.Level
        log      = [string]$Record.LogName
        message  = $message
        data     = $data
    }
}

function Get-PCDoctorEvents {
    # Hardware-related events from the System log for the last $Days days.
    # Only the providers and ids in $script:EventQueries are read.
    param([int]$Days = 30, [int]$MaxPerQuery = 200)
    $start = (Get-Date).AddDays(-$Days)
    $events = New-Object System.Collections.Generic.List[object]
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($query in $script:EventQueries) {
        $filter = @{ LogName = 'System'; ProviderName = $query.Provider; StartTime = $start }
        if ($query.Ids) { $filter['Id'] = $query.Ids }
        try {
            $found = @(Get-WinEvent -FilterHashtable $filter -MaxEvents $MaxPerQuery -ErrorAction Stop)
            foreach ($record in $found) { $events.Add((ConvertTo-PCDoctorEvent $record)) }
            if ($found.Count -ge $MaxPerQuery) {
                $errors.Add("More than $MaxPerQuery events from $($query.Provider); only the newest $MaxPerQuery were kept.")
            }
        } catch {
            # "No events found" and "this PC has no such provider" are the normal,
            # healthy answers. Anything else is worth telling the technician.
            $id = [string]$_.FullyQualifiedErrorId
            $text = [string]$_.Exception.Message
            $benign = ($id -like 'NoMatchingEventsFound*') -or ($id -like 'NoMatchingProvidersFound*') -or
                ($id -like 'ProviderNotFound*') -or ($text -match '(?i)no events were found|not an event provider|do not write events|could not be found')
            if (-not $benign) { $errors.Add("Could not read $($query.Provider) events: $text") }
        }
    }
    $sorted = @($events | Sort-Object { $_.time })
    return [ordered]@{
        window_days  = $Days
        collected_at = ConvertTo-PCDoctorIsoTime (Get-Date)
        events       = $sorted
        errors       = @($errors)
    }
}

function Get-PCDoctorEventSummary {
    # Plain counts for the console, so the technician sees red flags at once
    # even with no dashboard to hand. The real diagnosis is done by the analyzer.
    param($EventDocument)
    $events = @($EventDocument.events)
    $whea = @($events | Where-Object { $_.provider -eq 'Microsoft-Windows-WHEA-Logger' -and $_.id -ne 3 })
    $power = @($events | Where-Object { $_.provider -eq 'Microsoft-Windows-Kernel-Power' -and $_.id -eq 41 })
    $thermal = @($events | Where-Object { $_.provider -eq 'Microsoft-Windows-Kernel-Power' -and $_.id -eq 86 })
    $bugchecks = @($events | Where-Object { $_.provider -eq 'Microsoft-Windows-WER-SystemErrorReporting' -and $_.id -ne 1019 })
    $codes = @()
    foreach ($crash in $bugchecks) {
        $text = [string]$crash.data['param1']
        if (-not $text) { $text = [string]$crash.message }
        if ($text -match '(0x[0-9A-Fa-f]{8})') { $codes += $Matches[1].ToLowerInvariant() }
    }
    $disk = @($events | Where-Object { @('disk', 'storahci', 'stornvme', 'Ntfs', 'Microsoft-Windows-Ntfs') -contains $_.provider })
    $display = @($events | Where-Object { $_.provider -eq 'Display' })
    $memory = @($events | Where-Object { $_.provider -eq 'Microsoft-Windows-MemoryDiagnostics-Results' -and @(1102, 1202) -contains $_.id })
    return [ordered]@{
        whea_errors          = $whea.Count
        unexpected_shutdowns = $power.Count
        thermal_shutdowns    = $thermal.Count
        blue_screens         = $bugchecks.Count
        stop_codes           = @($codes | Sort-Object -Unique)
        disk_errors          = $disk.Count
        display_resets       = $display.Count
        memory_test_failures = $memory.Count
    }
}

# ------------------------------------------------------- every error and warning
# Optional, only when the technician asks (Collect-PCDoctor.ps1 -AllEvents):
# events_all.json, every Critical, Error and Warning event from these logs in
# the event window, newest first, each message scrubbed and cut. The
# Security log is never read.
$script:AllEventLogs = @('System', 'Application', 'Setup')
$script:AllEventsMax = 2000
# Under the analyzer's 3 MB limit for the file (loader.py).
$script:AllEventsMaxBytes = 2500000
$script:AllEventsMessageLength = 600

# What Protect-PCDoctorText was not written for: it scrubs hardware events,
# but the Application log is about programs and people, and its messages name
# accounts, mail addresses, addresses on the network and web links (review
# 2026-12-15). Account names: "DOMAIN\name", but not a registry key
# ("HKLM\SOFTWARE") or a Windows account ("NT AUTHORITY\SYSTEM").
$script:EventUrlPattern = '(?i)\b(?<scheme>https?|ftps?|wss?)://(?:[^\s/?#@"<>]*@)?(?<host>[^\s/?#"<>:@]+)(?::\d{1,5})?(?<rest>[/?#][^\s"<>]*)?'
$script:EventEmailPattern = '(?i)[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}'
$script:EventSidPattern = '(?i)\bS-1-(?:5-21|12-1)(?:-\d+)+'
$script:EventIPv4Pattern = '(?<!(?i:version|ver)[\s:=]{0,3})(?<![\w.])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![\w]|\.\d)'
# Two colons in a row or a hex letter, so a clock time ("10:30:45") stays.
$script:EventIPv6Pattern = '(?<![\w:])(?=[0-9A-Fa-f:]*(?:::|[A-Fa-f]))(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{1,4}(?:%\w+)?(?![\w:])'
$script:EventAccountPattern = '(?:(?<![\w\\])<computer>|(?<![\w\\<>.$-])(?<domain>[A-Za-z][\w.-]{0,62}))\\(?!<)(?<name>(?>[^\s\\"<>|:;,/()\[\]]+))(?![\\\w])'
# The domain is one word: "NT AUTHORITY" is matched as "AUTHORITY",
# "Window Manager\DWM-1" as "Manager", "Font Driver Host\UMFD-0" as "Host".
$script:EventDomainsKept = @('HKLM', 'HKCU', 'HKCR', 'HKU', 'HKCC', 'AUTHORITY', 'SERVICE', 'BUILTIN', 'APPPOOL', 'Manager', 'Host')

function Protect-PCDoctorEventMessage {
    # An event message for events_all.json: Protect-PCDoctorText, then
    # account names, mail addresses, SIDs, IP addresses and web link paths.
    # Scrubbed whole and cut only at the end, so a cut never leaves half an
    # address behind.
    param([string]$Text, [int]$MaxLength = 600)
    $clean = Protect-PCDoctorText -Text $Text -MaxLength ([Math]::Max(4 * $MaxLength, 2400))
    if (-not $clean) { return '' }
    $clean = [regex]::Replace($clean, $script:EventUrlPattern, {
            param($m)
            $value = $m.Groups['scheme'].Value + '://' + $m.Groups['host'].Value
            if ($m.Groups['rest'].Success) { $value += '/<path>' }
            return $value
        })
    $clean = [regex]::Replace($clean, $script:EventEmailPattern, '<email>')
    $clean = [regex]::Replace($clean, $script:EventSidPattern, '<sid>')
    $clean = [regex]::Replace($clean, $script:EventIPv4Pattern, '<ip>')
    $clean = [regex]::Replace($clean, $script:EventIPv6Pattern, '<ip>')
    $clean = [regex]::Replace($clean, $script:EventAccountPattern, {
            param($m)
            $domain = $m.Groups['domain']
            if ($domain.Success) {
                if ($script:EventDomainsKept -contains $domain.Value -or $domain.Value -like 'HKEY_*') { return $m.Value }
                return $domain.Value + '\<user>'
            }
            return '<computer>\<user>'
        })
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength) }
    return $clean.Trim()
}

function ConvertTo-PCDoctorAllEvent {
    # One event log record -> the small object kept in events_all.json: no
    # event data fields, only the message, scrubbed like every other text
    # and then some (Protect-PCDoctorEventMessage).
    param($Record)
    $message = ''
    try { $message = Protect-PCDoctorEventMessage -Text ([string]$Record.Message) -MaxLength $script:AllEventsMessageLength } catch { }
    return [ordered]@{
        time     = ConvertTo-PCDoctorIsoTime $Record.TimeCreated
        log      = Protect-PCDoctorText -Text ([string]$Record.LogName) -MaxLength 60
        provider = Protect-PCDoctorText -Text ([string]$Record.ProviderName) -MaxLength 200
        id       = [int]$Record.Id
        level    = Get-PCDoctorLevelName $Record.Level
        message  = $message
    }
}

function Select-PCDoctorNewestEvents {
    # The newest events, at most $MaxEvents of them and at most $MaxBytes of
    # compact JSON. Returns the events (newest first) and how many were left out.
    param([object[]]$Events = @(), [int]$MaxEvents = 2000, [long]$MaxBytes = 2500000)
    $sorted = @($Events | Where-Object { $null -ne $_ } | Sort-Object -Property @{ Expression = { [string]$_.time } } -Descending)
    $kept = New-Object System.Collections.Generic.List[object]
    [long]$bytes = 2
    foreach ($item in $sorted) {
        if ($kept.Count -ge $MaxEvents) { break }
        $size = [System.Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $item -Compress -Depth 3)) + 1
        if ($bytes + $size -gt $MaxBytes) { break }
        $bytes += $size
        $kept.Add($item)
    }
    # .ToArray(), not @($kept): Windows PowerShell 5.1 throws "Argument types
    # do not match" for @() over a List of ordered dictionaries here.
    return [ordered]@{ events = $kept.ToArray(); dropped = $sorted.Count - $kept.Count }
}

function Get-PCDoctorAllEvents {
    # Every Critical, Error and Warning event from System, Application and
    # Setup for the last $Days days: the document saved as events_all.json.
    param([int]$Days = 30, [int]$MaxEvents = $script:AllEventsMax, [long]$MaxBytes = $script:AllEventsMaxBytes)
    $start = (Get-Date).AddDays(-$Days)
    $records = New-Object System.Collections.Generic.List[object]
    $errors = New-Object System.Collections.Generic.List[string]
    $truncated = $false
    foreach ($log in $script:AllEventLogs) {
        try {
            $found = @(Get-WinEvent -FilterHashtable @{ LogName = $log; Level = @(1, 2, 3); StartTime = $start } -MaxEvents $MaxEvents -ErrorAction Stop)
            foreach ($record in $found) { $records.Add($record) }
            if ($found.Count -ge $MaxEvents) { $truncated = $true }
        } catch {
            $id = [string]$_.FullyQualifiedErrorId
            $text = [string]$_.Exception.Message
            $none = ($id -like 'NoMatchingEventsFound*') -or ($text -match '(?i)no events were found')
            if (-not $none) { $errors.Add("Could not read the $log log: " + (Protect-PCDoctorText -Text $text -MaxLength 300)) }
        }
    }
    # Messages are the slow part, so only the newest are turned into text.
    $newest = @($records | Sort-Object -Property TimeCreated -Descending | Select-Object -First $MaxEvents)
    if ($records.Count -gt $MaxEvents) { $truncated = $true }
    $converted = @(foreach ($record in $newest) { ConvertTo-PCDoctorAllEvent $record })
    $kept = Select-PCDoctorNewestEvents -Events $converted -MaxEvents $MaxEvents -MaxBytes $MaxBytes
    if ($kept.dropped -gt 0) { $truncated = $true }
    return [ordered]@{
        window_days  = $Days
        collected_at = ConvertTo-PCDoctorIsoTime (Get-Date)
        logs         = @($script:AllEventLogs)
        levels       = @('Critical', 'Error', 'Warning')
        max_events   = $MaxEvents
        truncated    = $truncated
        events       = @($kept.events)
        errors       = @($errors)
    }
}

function Write-PCDoctorCompactJson {
    # Like Write-PCDoctorJson, without the indentation (events_all.json is big).
    param($Object, [string]$Path)
    $json = ConvertTo-Json -InputObject $Object -Depth 4 -Compress
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# ------------------------------------------------- progress for the PC Doctor app
# The PC Doctor window starts the tests with a hidden window and shows their
# progress itself (its Test center). With -ProgressJson a test script writes
# where it is to a small JSON file, at most about once a second; with
# -StopFile it stops, exactly as if its stop key was pressed, once that file
# appears. Only fixed words and numbers go in the file: never a user or
# computer name, a path, a network name or an address (docs/run-format.md,
# "Progress file").

$script:ProgressKinds = @('check', 'disk', 'network', 'memory', 'cpu')
$script:ProgressOutcomes = @('ok', 'stopped', 'error')
$script:ProgressCheckSteps = @('specs', 'safety', 'startup', 'events', 'disks', 'upload')
$script:ProgressCpuLoads = @('vector', 'vector4', 'scalar')
# A loop that runs once a second is a few milliseconds early now and then;
# 0.95 s keeps every one of its writes without ever writing twice a second.
$script:ProgressMinSeconds = 0.95

function New-PCDoctorProgressWriter {
    # What Write-PCDoctorProgress and Test-PCDoctorStopRequested need, or
    # $null when neither file was given (then both do nothing).
    param([string]$Path = '', [string]$StopFile = '', [string]$Kind = 'check')
    if (-not $Path -and -not $StopFile) { return $null }
    if ($script:ProgressKinds -notcontains $Kind) { throw "Unknown progress kind '$Kind'" }
    $fullPath = ''
    if ($Path) { $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }
    $fullStop = ''
    if ($StopFile) { $fullStop = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StopFile) }
    return @{
        Path      = $fullPath
        StopFile  = $fullStop
        Kind      = $Kind
        Clock     = [System.Diagnostics.Stopwatch]::StartNew()
        LastWrite = [double]-10.0
        Phase     = ''
        Percent   = $null
        Live      = $null
        Done      = $false
    }
}

function ConvertTo-PCDoctorProgressNumber {
    # A finite number rounded to $Digits decimals, or $null (no value, not a
    # number, NaN or infinite). -Whole returns an Int64.
    param($Value, [int]$Digits = 1, [switch]$Whole)
    if ($null -eq $Value -or $Value -is [string] -or $Value -is [bool]) { return $null }
    $number = 0.0
    try { $number = [double]$Value } catch { return $null }
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number)) { return $null }
    if ($Whole) {
        if ([math]::Abs($number) -ge 9.0e18) { return $null }
        return [int64][math]::Round($number)
    }
    return [math]::Round($number, $Digits)
}

function ConvertTo-PCDoctorProgressText {
    # Plain text for the progress file: no path, name or control character.
    param([string]$Text, [int]$MaxLength = 120)
    return (ConvertTo-PCDoctorPrintable -Text (Protect-PCDoctorText -Text $Text -MaxLength $MaxLength) -MaxLength $MaxLength)
}

function ConvertTo-PCDoctorProgressDocument {
    # The progress file's content (docs/run-format.md "Progress file").
    param(
        [string]$Kind,
        [string]$Phase = '',
        $Percent = $null,
        [double]$ElapsedSeconds = 0,
        $RemainingSeconds = $null,
        $Live = $null,
        [switch]$Done,
        [string]$Outcome = 'ok',
        [string]$Message = '',
        [string]$Zip = ''
    )
    $percentValue = ConvertTo-PCDoctorProgressNumber -Value $Percent -Digits 1
    if ($null -ne $percentValue) { $percentValue = [math]::Min(100.0, [math]::Max(0.0, [double]$percentValue)) }
    $remainingValue = ConvertTo-PCDoctorProgressNumber -Value $RemainingSeconds -Whole
    if ($null -ne $remainingValue -and $remainingValue -lt 0) { $remainingValue = [int64]0 }
    $elapsedValue = ConvertTo-PCDoctorProgressNumber -Value $ElapsedSeconds -Whole
    if ($null -eq $elapsedValue -or $elapsedValue -lt 0) { $elapsedValue = [int64]0 }
    $liveValue = $Live
    if ($null -eq $liveValue) { $liveValue = [ordered]@{} }
    $document = [ordered]@{
        v           = 1
        kind        = $Kind
        phase       = ConvertTo-PCDoctorProgressText -Text $Phase -MaxLength 120
        percent     = $percentValue
        elapsed_s   = $elapsedValue
        remaining_s = $remainingValue
        live        = $liveValue
        done        = [bool]$Done
    }
    if ($Done) {
        if ($script:ProgressOutcomes -notcontains $Outcome) { $Outcome = 'error' }
        $document.outcome = $Outcome
        $document.message = ConvertTo-PCDoctorProgressText -Text $Message -MaxLength 300
        # The zip's file name only, never its folder (it holds the user name).
        $zipName = $null
        if ($Zip) {
            $leaf = [System.IO.Path]::GetFileName($Zip)
            if ($leaf -cmatch '^PCDoctor-[a-z]+-\d{8}-\d{6}\.zip\z') { $zipName = $leaf }
        }
        $document.zip = $zipName
    }
    return $document
}

function Write-PCDoctorFileAtomic {
    # Writes text (UTF-8, no byte-order mark) to <Path>.tmp, then moves it
    # over <Path>, so a reader never sees half a file. The .tmp file is
    # created new each time, never written through a link someone put there,
    # and nothing is written over a folder. Returns $true when written.
    param([string]$Path, [string]$Text)
    $tmp = $Path + '.tmp'
    try {
        if (Test-Path -LiteralPath $Path -PathType Container) { return $false }
        $existing = Get-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        if ($existing) {
            if ($existing.PSIsContainer) { return $false }
            [System.IO.File]::Delete($tmp)
        }
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text)
        $stream = New-Object System.IO.FileStream($tmp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
        return $true
    } catch {
        try {
            $left = Get-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            if ($left -and -not $left.PSIsContainer) { [System.IO.File]::Delete($tmp) }
        } catch { }
        return $false
    }
}

function Write-PCDoctorProgress {
    # Writes the progress file, at most about once a second (-Force: now).
    # Does nothing without -ProgressJson or after Complete-PCDoctorProgress.
    param($Writer, [string]$Phase = '', $Percent = $null, $RemainingSeconds = $null, $Live = $null, [switch]$Force)
    if (-not $Writer -or $Writer.Done) { return }
    $Writer.Phase = $Phase
    $Writer.Percent = $Percent
    $Writer.Live = $Live
    if (-not $Writer.Path) { return }
    $now = $Writer.Clock.Elapsed.TotalSeconds
    if (-not $Force -and ($now - $Writer.LastWrite) -lt $script:ProgressMinSeconds) { return }
    $document = ConvertTo-PCDoctorProgressDocument -Kind $Writer.Kind -Phase $Phase -Percent $Percent -ElapsedSeconds $now `
        -RemainingSeconds $RemainingSeconds -Live $Live
    $json = ConvertTo-Json -InputObject $document -Depth 6 -Compress
    if (Write-PCDoctorFileAtomic -Path $Writer.Path -Text $json) { $Writer.LastWrite = $now }
}

function Complete-PCDoctorProgress {
    # The last write: "done": true, the outcome (ok, stopped or error), a
    # plain message and the zip's file name. Tried for up to 2 seconds if the
    # file is busy; only the first call counts.
    param($Writer, [string]$Outcome = 'ok', [string]$Message = '', [string]$ZipPath = '', $Live = $null)
    if (-not $Writer -or $Writer.Done) { return }
    $Writer.Done = $true
    if (-not $Writer.Path) { return }
    if ($null -ne $Live) { $Writer.Live = $Live }
    $percent = $Writer.Percent
    $remaining = $null
    $phase = 'Stopped on an error'
    if ($Outcome -eq 'ok') { $percent = 100; $remaining = 0; $phase = 'Finished' }
    elseif ($Outcome -eq 'stopped') { $phase = 'Stopped' }
    $document = ConvertTo-PCDoctorProgressDocument -Kind $Writer.Kind -Phase $phase -Percent $percent `
        -ElapsedSeconds $Writer.Clock.Elapsed.TotalSeconds -RemainingSeconds $remaining -Live $Writer.Live `
        -Done -Outcome $Outcome -Message $Message -Zip $ZipPath
    $json = ConvertTo-Json -InputObject $document -Depth 6 -Compress
    for ($attempt = 0; $attempt -lt 10; $attempt++) {
        if (Write-PCDoctorFileAtomic -Path $Writer.Path -Text $json) { return }
        Start-Sleep -Milliseconds 200
    }
}

function Test-PCDoctorStopRequested {
    # True once the -StopFile exists. The scripts call it about once a second.
    param($Writer)
    if (-not $Writer -or -not $Writer.StopFile) { return $false }
    try { return [bool](Test-Path -LiteralPath $Writer.StopFile) } catch { return $false }
}

function ConvertTo-PCDoctorCheckProgressLive {
    # live for a check: the step running now (or $null).
    param([string]$Step = '')
    $value = $null
    if ($script:ProgressCheckSteps -contains $Step) { $value = $Step }
    return [ordered]@{ step = $value }
}

function ConvertTo-PCDoctorCpuProgressLive {
    # live for the CPU load and power tests and the monitor: the load test's
    # threads, work units per second, errors and kernel ($null with no test
    # running), and the CPU's temperature, power and clock from the sample.
    param($Status = $null, $Sample = $null)
    $live = [ordered]@{
        threads = $null; units_per_s = $null; errors = $null
        cpu_temp_c = $null; cpu_power_w = $null; cpu_clock_mhz = $null; load = $null
    }
    if ($Status) {
        $units = [long]0
        $threads = 0
        foreach ($count in @($Status.Units)) { $units += [long]$count; $threads++ }
        $live.threads = $threads
        $seconds = [double]$Status.Seconds
        if ($seconds -gt 0) { $live.units_per_s = ConvertTo-PCDoctorProgressNumber -Value ([double]$units / $seconds) -Whole }
        $live.errors = [int64](Get-PCDoctorLoadTestErrorCount -Status $Status)
        if ($script:ProgressCpuLoads -contains [string]$Status.Load) { $live.load = [string]$Status.Load }
    }
    if ($Sample) {
        foreach ($column in @('cpu_temp_c', 'cpu_power_w')) {
            if ($Sample.Contains($column)) { $live[$column] = ConvertTo-PCDoctorProgressNumber -Value $Sample[$column] -Digits 1 }
        }
        if ($Sample.Contains('cpu_clock_mhz')) { $live.cpu_clock_mhz = ConvertTo-PCDoctorProgressNumber -Value $Sample['cpu_clock_mhz'] -Whole }
    }
    return $live
}

# Block size of each disk test, for IOPS from its speed (the same sizes as
# $script:DiskTests in PCDoctorDiskTest.psm1).
$script:ProgressDiskBlocks = [ordered]@{
    seq_read = 1048576; seq_write = 1048576; rand_read_qd1 = 4096; rand_write_qd1 = 4096; rand_read_qd32 = 4096; rand_write_qd32 = 4096
}

function ConvertTo-PCDoctorDiskProgressLive {
    # live for the disk test: the step running ("prepare" while the test
    # file is made and written, then the test's name), its speed now in MB/s,
    # IOPS worked out from that test's block size, and the data errors so far.
    param([string]$Phase = '', [string]$CurrentTest = '', $MegabytesPerSecond = $null, $Errors = $null)
    $test = $null
    $block = 0
    if ($Phase -eq 'creating' -or $Phase -eq 'preparing') { $test = 'prepare' }
    elseif ($Phase -eq 'testing' -and $CurrentTest -and $script:ProgressDiskBlocks.Contains($CurrentTest)) {
        $test = $CurrentTest
        $block = [int]$script:ProgressDiskBlocks[$CurrentTest]
    }
    $speed = $null
    $iops = $null
    if ($test) {
        $speed = ConvertTo-PCDoctorProgressNumber -Value $MegabytesPerSecond -Digits 1
        # From the unrounded speed: 61.44 MB/s of 4 KiB blocks is 15000 IOPS,
        # not the 14990 that the speed rounded to 61.4 would give.
        if ($null -ne $speed -and $block -gt 0) { $iops = ConvertTo-PCDoctorProgressNumber -Value ([double]$MegabytesPerSecond * 1000000.0 / $block) -Whole }
    }
    return [ordered]@{ test = $test; mb_s = $speed; iops = $iops; errors = (ConvertTo-PCDoctorProgressNumber -Value $Errors -Whole) }
}

function Get-PCDoctorDiskProgressRemaining {
    # Seconds left in the disk test, or $null while the test file is still
    # being written (that takes as long as the drive needs). After that every
    # test runs for $SecondsPerTest, and the file counted as one of them in
    # $Percent (0-100 over $Tests + 1 parts).
    param($Percent, [string]$Phase, [int]$Tests, [double]$SecondsPerTest)
    if ($Phase -ne 'testing' -or $Tests -le 0 -or $null -eq $Percent) { return $null }
    $left = (100.0 - [double]$Percent) / 100.0 * ($Tests + 1) * $SecondsPerTest
    return [int64][math]::Ceiling([math]::Max(0.0, $left))
}

function ConvertTo-PCDoctorNetworkProgressLive {
    # live for the network test, per target in the order pinged: the last
    # round trip ($null: lost), the share lost so far and the median of the
    # replies so far; and the Wi-Fi signal ($null on a cable). Targets are
    # only "router", 1.1.1.1 and 8.8.8.8, never the router's address.
    param([string[]]$Names, [object[]]$Last, [int[]]$Lost, [int]$Rounds, [hashtable]$Samples, $WifiSignal = $null)
    $targets = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt @($Names).Count; $i++) {
        $name = [string]$Names[$i]
        if (@('router', '1.1.1.1', '8.8.8.8') -notcontains $name) { continue }
        $values = New-Object System.Collections.Generic.List[double]
        if ($Samples -and $Samples.ContainsKey($name)) {
            foreach ($reply in $Samples[$name]) { if ($null -ne $reply) { $values.Add([double]$reply) } }
        }
        $median = $null
        if ($values.Count -gt 0) {
            $sorted = $values.ToArray()
            [Array]::Sort($sorted)
            $median = ConvertTo-PCDoctorProgressNumber -Value $sorted[[int][math]::Ceiling(0.5 * $sorted.Count) - 1] -Digits 1
        }
        $lastValue = $null
        if ($null -ne $Last -and $i -lt $Last.Count) { $lastValue = ConvertTo-PCDoctorProgressNumber -Value $Last[$i] -Digits 1 }
        $loss = $null
        if ($Rounds -gt 0 -and $null -ne $Lost -and $i -lt $Lost.Count) { $loss = ConvertTo-PCDoctorProgressNumber -Value (100.0 * $Lost[$i] / $Rounds) -Digits 1 }
        $targets.Add([ordered]@{ name = $name; last_ms = $lastValue; loss_pct = $loss; median_ms = $median })
    }
    return [ordered]@{ targets = $targets.ToArray(); wifi_signal_pct = (ConvertTo-PCDoctorProgressNumber -Value $WifiSignal -Whole) }
}

function ConvertTo-PCDoctorMemoryProgressLive {
    # live for the memory test: the pass running (from 1; $null before the
    # first), the fewest passes (0: until stopped), the pattern, the speed,
    # the GiB under test and the errors so far.
    param($Pass = $null, [int]$Passes = 0, [string]$Pattern = '', $GigabytesPerSecond = $null, $BytesTested = $null, $Errors = $null)
    $passValue = $null
    if ($null -ne $Pass) { $passValue = [int]$Pass + 1 }
    $patternValue = $null
    if ($Pattern -cmatch '^[a-z ]{1,40}\z') { $patternValue = $Pattern }
    $tested = $null
    if ($null -ne $BytesTested) { $tested = ConvertTo-PCDoctorProgressNumber -Value ([double]$BytesTested / 1GB) -Digits 1 }
    return [ordered]@{
        pass       = $passValue
        passes_min = $Passes
        pattern    = $patternValue
        gb_s       = (ConvertTo-PCDoctorProgressNumber -Value $GigabytesPerSecond -Digits 1)
        gb_tested  = $tested
        errors     = (ConvertTo-PCDoctorProgressNumber -Value $Errors -Whole)
    }
}

function Get-PCDoctorMemoryProgressRemaining {
    # Seconds left in the memory test from how far it is ($null when it runs
    # until stopped or has not started testing).
    param($Percent, [double]$ElapsedSeconds, [int]$Passes)
    if ($Passes -le 0 -or $null -eq $Percent -or [double]$Percent -le 0 -or $ElapsedSeconds -le 0) { return $null }
    $left = $ElapsedSeconds * (100.0 - [double]$Percent) / [double]$Percent
    return [int64][math]::Ceiling([math]::Max(0.0, $left))
}

# ------------------------------------------------------ full event logs (.evtx)
# Optional, for the technician (-ExportEventLogs, -EventLogsOnly, or "Save
# event logs" in the PC Doctor window): the whole System, Application and
# Setup logs as .evtx files in a new folder next to the runs. They hold user
# names, program and file paths and more, so they are NEVER put in a run zip
# or uploaded; they stay on this PC (docs/privacy.md).

function Get-PCDoctorEventLogFolderName {
    param([datetime]$Started = (Get-Date))
    return 'PCDoctor-eventlogs-' + $Started.ToString('yyyyMMdd-HHmmss', $script:Invariant)
}

function Get-PCDoctorEventLogExportArguments {
    # wevtutil's arguments to save one log to a file: the whole log, or only
    # the last $Days days (a query on the event time, in milliseconds). No
    # spaces in the query, so it passes through as one argument unchanged.
    param([string]$Log, [string]$File, [int]$Days = 30, [switch]$WholeLog)
    $arguments = @('epl', $Log, $File, '/ow:true')
    if (-not $WholeLog) {
        [long]$ms = [long]$Days * 86400000
        $arguments += ('/q:*[System[TimeCreated[timediff(@SystemTime)<=' + $ms.ToString($script:Invariant) + ']]]')
    }
    return , $arguments
}

function Get-PCDoctorOpenFolderArguments {
    # explorer.exe's argument to open a folder the collector made. $null for a
    # path that is empty, not absolute, or holds a double quote.
    param([string]$Path)
    if (-not $Path -or $Path.Contains('"') -or $Path -notmatch '^(?:[A-Za-z]:\\|\\\\)') { return $null }
    return ('"{0}"' -f $Path)
}

function Invoke-PCDoctorWevtutil {
    # wevtutil.exe from System32 (never a copy elsewhere), run from System32.
    param([string[]]$ArgumentList)
    $system = Get-PCDoctorSystemFolder
    $path = $null
    if ($system) { $path = Join-Path $system 'wevtutil.exe' }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [ordered]@{ exit_code = -1; output = 'wevtutil.exe was not found in System32.' }
    }
    Push-Location -LiteralPath $system
    try {
        $output = & $path @ArgumentList 2>&1
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    return [ordered]@{ exit_code = [int]$code; output = (@($output | ForEach-Object { [string]$_ }) -join ' ').Trim() }
}

function Get-PCDoctorEventLogReadme {
    param([string]$Range, [datetime]$Saved = (Get-Date))
    return @(
        'PC Doctor: the Windows event logs of this PC',
        '',
        "Saved $($Saved.ToString('yyyy-MM-dd HH:mm', $script:Invariant)): the System, Application and Setup logs, $Range.",
        'Open a file in Event Viewer: Action > Open Saved Log.',
        '',
        'These files hold user names, program and file paths, network names and more.',
        'PC Doctor never puts them in a run zip and never uploads them. Keep them on',
        'this PC or the shop''s own storage, delete them when the job is done, and do',
        'not send them to anyone you would not show this PC to.',
        'The Security log is not saved.'
    )
}

function Export-PCDoctorEventLogs {
    # Saves each log as <log>.evtx into $Folder, which must not exist yet.
    # Returns one result per log: log, file, saved, bytes, error.
    param([Parameter(Mandatory)][string]$Folder, [int]$Days = 30, [switch]$WholeLog, [string[]]$Logs = $script:AllEventLogs)
    if (Test-Path -LiteralPath $Folder) { throw "The folder $Folder already exists." }
    $null = New-Item -ItemType Directory -Path $Folder -ErrorAction Stop
    $range = $(if ($WholeLog) { 'the whole logs' } else { "the last $Days days" })
    [System.IO.File]::WriteAllLines((Join-Path $Folder 'README.txt'), [string[]](Get-PCDoctorEventLogReadme -Range $range), (New-Object System.Text.UTF8Encoding($false)))
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($log in $Logs) {
        $file = Join-Path $Folder ($log + '.evtx')
        $arguments = Get-PCDoctorEventLogExportArguments -Log $log -File $file -Days $Days -WholeLog:$WholeLog
        $answer = Invoke-PCDoctorWevtutil -ArgumentList $arguments
        $saved = ($answer.exit_code -eq 0) -and (Test-Path -LiteralPath $file -PathType Leaf)
        $bytes = $null
        if ($saved) { $bytes = (Get-Item -LiteralPath $file).Length }
        $problem = $null
        if (-not $saved) {
            $problem = ConvertTo-PCDoctorPrintable -Text $answer.output -MaxLength 300
            if (-not $problem) { $problem = "wevtutil ended with code $($answer.exit_code)" }
        }
        $results.Add([ordered]@{ log = $log; file = $file; saved = $saved; bytes = $bytes; error = $problem })
    }
    return $results.ToArray()  # not @($results): see Select-PCDoctorNewestEvents
}

function Save-PCDoctorEventLogs {
    # The console side of the export: says what is saved and where, that the
    # files stay on this PC, and opens the folder. Returns the folder, or
    # $null when nothing could be saved.
    param([Parameter(Mandatory)][string]$OutputDir, [int]$Days = 30, [switch]$WholeLog, [datetime]$Started = (Get-Date), [switch]$Open)
    $folder = Join-Path $OutputDir (Get-PCDoctorEventLogFolderName -Started $Started)
    $range = $(if ($WholeLog) { 'the whole logs' } else { "the last $Days days" })
    Write-Host "  Saving the System, Application and Setup event logs ($range) ..."
    try {
        if (-not (Test-Path -LiteralPath $OutputDir)) { $null = New-Item -ItemType Directory -Path $OutputDir -ErrorAction Stop }
        $results = Export-PCDoctorEventLogs -Folder $folder -Days $Days -WholeLog:$WholeLog
    } catch {
        Write-Host "  Could not save the event logs: $(ConvertTo-PCDoctorPrintable -Text $_.Exception.Message)" -ForegroundColor Red
        return $null
    }
    foreach ($result in $results) {
        if ($result.saved) {
            Write-Host ('    {0,-12} saved ({1:N1} MB)' -f $result.log, ($result.bytes / 1MB))
        } else {
            Write-Host ('    {0,-12} not saved: {1}' -f $result.log, $result.error) -ForegroundColor Yellow
        }
    }
    if (@($results | Where-Object { -not $_.saved }).Count -gt 0 -and -not (Test-PCDoctorAdmin)) {
        Write-Host '    A log that was not saved may need administrator rights: run PCDoctor.cmd -EventLogsOnly and allow it.' -ForegroundColor Yellow
    }
    Write-Host "  Event logs folder: $folder" -ForegroundColor Green
    Write-Host '  These files hold user names and program paths. They stay on this PC: PC Doctor' -ForegroundColor Cyan
    Write-Host '  never puts them in the run zip and never uploads them.' -ForegroundColor Cyan
    if ($Open) {
        $argument = Get-PCDoctorOpenFolderArguments -Path $folder
        if ($argument) {
            try { Start-Process -FilePath (Join-Path (Get-PCDoctorWindowsFolder) 'explorer.exe') -ArgumentList $argument -WorkingDirectory (Get-PCDoctorSystemFolder) -ErrorAction Stop } catch { }
        }
    }
    if (@($results | Where-Object { $_.saved }).Count -eq 0) { return $null }
    return $folder
}

# ------------------------------------------------------------------ disks

function Get-PCDoctorNumberOrNull {
    param($Value)
    if ($null -eq $Value) { return $null }
    try { return [int64]$Value } catch { return $null }
}

function ConvertTo-PCDoctorDiskNumber {
    # Get-PhysicalDisk's DeviceId is the Windows disk number as text ("3"),
    # the "Disk 3" that disk events name. Anything else -> $null.
    param($Value)
    if ($null -eq $Value) { return $null }
    $number = 0
    $styles = [System.Globalization.NumberStyles]::Integer
    if (-not [int]::TryParse(([string]$Value).Trim(), $styles, $script:Invariant, [ref]$number)) { return $null }
    if ($number -lt 0) { return $null }
    return $number
}

function ConvertTo-PCDoctorPhysicalDisk {
    # One Get-PhysicalDisk object -> one entry of physical_disks[].
    # SerialNumber is deliberately never read.
    param($Disk, $Reliability)
    return [ordered]@{
        name               = Protect-PCDoctorText -Text (Get-PCDoctorTrimmed $Disk.FriendlyName) -MaxLength 100
        media_type         = [string]$Disk.MediaType
        bus_type           = [string]$Disk.BusType
        health_status      = [string]$Disk.HealthStatus
        operational_status = (@($Disk.OperationalStatus) -join ', ')
        size_bytes         = Get-PCDoctorNumberOrNull $Disk.Size
        firmware           = Get-PCDoctorTrimmed $Disk.FirmwareVersion
        reliability        = $Reliability
        number             = ConvertTo-PCDoctorDiskNumber $Disk.DeviceId
    }
}

function Get-PCDoctorDisks {
    # Disk health as Windows reports it. Serial numbers and volume labels are
    # deliberately left out.
    $warnings = New-Object System.Collections.Generic.List[string]
    $physical = @()
    $disks = @()
    try { $disks = @(Get-PhysicalDisk -ErrorAction Stop) }
    catch { $warnings.Add("Could not list physical disks: $($_.Exception.Message)") }
    $reliabilityFailed = New-Object System.Collections.Generic.List[string]
    foreach ($disk in $disks) {
        $reliability = $null
        try {
            $counter = $disk | Get-StorageReliabilityCounter -ErrorAction Stop
            if ($counter) {
                $reliability = [ordered]@{
                    temperature_c            = Get-PCDoctorNumberOrNull $counter.Temperature
                    temperature_max_c        = Get-PCDoctorNumberOrNull $counter.TemperatureMax
                    wear_pct                 = Get-PCDoctorNumberOrNull $counter.Wear
                    read_errors_total        = Get-PCDoctorNumberOrNull $counter.ReadErrorsTotal
                    read_errors_uncorrected  = Get-PCDoctorNumberOrNull $counter.ReadErrorsUncorrected
                    write_errors_total       = Get-PCDoctorNumberOrNull $counter.WriteErrorsTotal
                    write_errors_uncorrected = Get-PCDoctorNumberOrNull $counter.WriteErrorsUncorrected
                    power_on_hours           = Get-PCDoctorNumberOrNull $counter.PowerOnHours
                    start_stop_cycles        = Get-PCDoctorNumberOrNull $counter.StartStopCycleCount
                }
            }
        } catch { $reliabilityFailed.Add([string]$disk.FriendlyName) }
        $physical += ConvertTo-PCDoctorPhysicalDisk -Disk $disk -Reliability $reliability
    }
    if ($reliabilityFailed.Count -gt 0) {
        if (-not (Test-PCDoctorAdmin)) {
            $warnings.Add('Disk wear, temperature and error counters could not be read (this needs administrator rights).')
        } else {
            # As administrator, a drive behind a USB adapter, a RAID or Intel RST
            # (VMD) controller often does not pass these counters on.
            $warnings.Add("Disk wear, temperature and error counters could not be read for $($reliabilityFailed.Count) of $($disks.Count) drive(s) (common for USB drives and drives behind RAID or Intel RST controllers).")
        }
    }

    $volumes = @()
    $systemLetter = ''
    if ($env:SystemDrive) { $systemLetter = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    try {
        foreach ($volume in @(Get-Volume -ErrorAction Stop)) {
            if (-not $volume.DriveLetter) { continue }
            if ([string]$volume.DriveType -ne 'Fixed') { continue }
            $letter = ([string]$volume.DriveLetter).ToUpperInvariant()
            # Which disk holds it, so the analysis can tell whether Windows is
            # on a hard disk or an SSD. $null for Storage Spaces and the like.
            $diskNumber = $null
            try {
                $partition = @(Get-Partition -DriveLetter $letter[0] -ErrorAction Stop) | Select-Object -First 1
                if ($partition) { $diskNumber = ConvertTo-PCDoctorDiskNumber $partition.DiskNumber }
            } catch { }
            $volumes += [ordered]@{
                drive_letter  = $letter
                file_system   = Get-PCDoctorTrimmed $volume.FileSystem
                size_bytes    = Get-PCDoctorNumberOrNull $volume.Size
                free_bytes    = Get-PCDoctorNumberOrNull $volume.SizeRemaining
                health_status = [string]$volume.HealthStatus
                is_system     = ($letter -eq $systemLetter)
                disk_number   = $diskNumber
            }
        }
    } catch { $warnings.Add("Could not list volumes: $($_.Exception.Message)") }

    return [ordered]@{
        physical_disks = @($physical)
        volumes        = @($volumes)
        warnings       = @($warnings)
    }
}

# ---------------------------------------------------------------- sensors

function ConvertTo-PCDoctorNumber {
    # "45.0 C", "7,5 GB", 45.2 or $null -> a number (or $null).
    # Data sizes with a unit are returned in megabytes so two of them compare.
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [double] -or $Value -is [single] -or $Value -is [int] -or $Value -is [long] -or $Value -is [decimal]) {
        $number = [double]$Value
        if ([double]::IsNaN($number) -or [double]::IsInfinity($number)) { return $null }
        return $number
    }
    $text = ([string]$Value).Trim()
    if ($text -notmatch '(-?\d+(?:[.,]\d+)?)\s*([KMGT]B)?') { return $null }
    $number = [double]::Parse($Matches[1].Replace(',', '.'), $script:Invariant)
    switch ($Matches[2]) {
        'KB' { $number = $number / 1024 }
        'GB' { $number = $number * 1024 }
        'TB' { $number = $number * 1024 * 1024 }
    }
    return $number
}

function ConvertFrom-PCDoctorLhmTree {
    # Flatten LibreHardwareMonitor's data.json tree into a list of sensors.
    # Field names (SensorId, Type, Text, RawValue, Value, Children) were read
    # from LibreHardwareMonitor's HttpServer.cs.
    param($Node)
    $out = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Stack
    $stack.Push($Node)
    while ($stack.Count -gt 0) {
        $current = $stack.Pop()
        if ($null -eq $current) { continue }
        $sensorId = $null
        try { $sensorId = $current.SensorId } catch { }
        if ($sensorId) {
            $raw = $null
            try { $raw = $current.RawValue } catch { }
            if ($null -eq $raw) { try { $raw = $current.Value } catch { } }
            $out.Add([pscustomobject]@{
                    SensorId = [string]$sensorId
                    Type     = [string]$current.Type
                    Text     = [string]$current.Text
                    Value    = ConvertTo-PCDoctorNumber $raw
                })
        }
        $children = $null
        try { $children = $current.Children } catch { }
        foreach ($child in @($children)) { if ($null -ne $child) { $stack.Push($child) } }
    }
    return , $out.ToArray()
}

function Select-PCDoctorGpuPrefix {
    # Which graphics adapter to follow: a graphics card before integrated
    # graphics. Decided once, on the first sample, so the columns never switch
    # adapters halfway through a run.
    param([object[]]$Sensors)
    $prefixes = @($Sensors | ForEach-Object { if ($_.SensorId -match '^(/gpu-[a-z-]+/\d+)/') { $Matches[1] } } | Sort-Object -Unique)
    if ($prefixes.Count -eq 0) { return $null }
    foreach ($kind in @('/gpu-nvidia/', '/gpu-amd/', '/gpu-intel/')) {
        $match = @($prefixes | Where-Object { $_.StartsWith($kind) })
        if ($match.Count -gt 0) { return $match[0] }
    }
    return $prefixes[0]
}

function Get-PCDoctorSensorValue {
    # The first sensor of a type whose name is one of $Names (in that order).
    param([object[]]$Sensors, [string]$Type, [string[]]$Names)
    foreach ($name in $Names) {
        foreach ($sensor in $Sensors) {
            if ($sensor.Type -eq $Type -and $sensor.Text -eq $name -and $null -ne $sensor.Value) { return $sensor.Value }
        }
    }
    return $null
}

function ConvertTo-PCDoctorSample {
    # LibreHardwareMonitor sensors -> one row of sensors.csv (a hashtable with
    # the fixed column names; a missing reading is $null).
    # Sensor names were read from LibreHardwareMonitor's source: IntelCpu.cs,
    # Amd17Cpu.cs, GenericCpu.cs, NvidiaGpu.cs, AmdGpu.cs, TotalMemory.cs.
    param([object[]]$Sensors, [string]$GpuPrefix)
    $sample = @{}
    foreach ($column in $script:SensorColumns) { $sample[$column] = $null }
    if (-not $Sensors -or $Sensors.Count -eq 0) { return $sample }

    $cpu = @($Sensors | Where-Object { $_.SensorId -match '^/(intelcpu|amdcpu)/0/' })
    if ($cpu.Count -gt 0) {
        $temp = Get-PCDoctorSensorValue $cpu 'Temperature' @('CPU Package', 'Core (Tctl/Tdie)', 'Core (Tdie)', 'Core (Tctl)', 'Core Max', 'CCDs Max (Tdie)', 'Core Average')
        if ($null -eq $temp) {
            $others = @($cpu | Where-Object { $_.Type -eq 'Temperature' -and $_.Text -notmatch 'Distance' -and $null -ne $_.Value } | ForEach-Object { $_.Value })
            if ($others.Count -gt 0) { $temp = ($others | Measure-Object -Maximum).Maximum }
        }
        $sample['cpu_temp_c'] = $temp
        $sample['cpu_load_pct'] = Get-PCDoctorSensorValue $cpu 'Load' @('CPU Total')
        $coreMax = Get-PCDoctorSensorValue $cpu 'Load' @('CPU Core Max')
        if ($null -eq $coreMax) {
            $loads = @($cpu | Where-Object { $_.Type -eq 'Load' -and $_.Text -match 'Core #\d+' -and $null -ne $_.Value } | ForEach-Object { $_.Value })
            if ($loads.Count -gt 0) { $coreMax = ($loads | Measure-Object -Maximum).Maximum }
        }
        $sample['cpu_core_max_load_pct'] = $coreMax
        $clock = Get-PCDoctorSensorValue $cpu 'Clock' @('Cores (Average)')
        if ($null -eq $clock) {
            $clocks = @($cpu | Where-Object { $_.Type -eq 'Clock' -and $_.Text -match 'Core #\d+$' -and $null -ne $_.Value } | ForEach-Object { $_.Value })
            if ($clocks.Count -gt 0) { $clock = ($clocks | Measure-Object -Average).Average }
        }
        $sample['cpu_clock_mhz'] = $clock
        $sample['cpu_power_w'] = Get-PCDoctorSensorValue $cpu 'Power' @('CPU Package', 'Package')
    }

    if (-not $GpuPrefix) { $GpuPrefix = Select-PCDoctorGpuPrefix $Sensors }
    if ($GpuPrefix) {
        $gpu = @($Sensors | Where-Object { $_.SensorId.StartsWith($GpuPrefix + '/') })
        $sample['gpu_temp_c'] = Get-PCDoctorSensorValue $gpu 'Temperature' @('GPU Core')
        $sample['gpu_hotspot_c'] = Get-PCDoctorSensorValue $gpu 'Temperature' @('GPU Hot Spot')
        $sample['gpu_load_pct'] = Get-PCDoctorSensorValue $gpu 'Load' @('GPU Core', 'D3D 3D')
        $sample['gpu_clock_mhz'] = Get-PCDoctorSensorValue $gpu 'Clock' @('GPU Core')
        $sample['gpu_power_w'] = Get-PCDoctorSensorValue $gpu 'Power' @('GPU Package', 'GPU Power', 'GPU Core')
        $fans = @($gpu | Where-Object { $_.Type -eq 'Fan' -and $null -ne $_.Value })
        if ($fans.Count -gt 0) { $sample['gpu_fan_rpm'] = $fans[0].Value }
        # Used / total is a ratio, so it does not matter which unit the
        # LibreHardwareMonitor version reports data sizes in.
        $used = $null
        $total = $null
        foreach ($type in @('SmallData', 'Data')) {
            if ($null -eq $used) { $used = Get-PCDoctorSensorValue $gpu $type @('GPU Memory Used') }
            if ($null -eq $total) { $total = Get-PCDoctorSensorValue $gpu $type @('GPU Memory Total') }
        }
        if ($null -ne $used -and $null -ne $total -and $total -gt 0) {
            $sample['gpu_vram_used_pct'] = [math]::Min(100.0, 100.0 * $used / $total)
        } else {
            $sample['gpu_vram_used_pct'] = Get-PCDoctorSensorValue $gpu 'Load' @('GPU Memory')
        }
    }

    $ram = @($Sensors | Where-Object { $_.SensorId -match '^/ram/' })
    if ($ram.Count -gt 0) { $sample['ram_used_pct'] = Get-PCDoctorSensorValue $ram 'Load' @('Memory') }
    return $sample
}

function Get-PCDoctorLhmSensors {
    # Read LibreHardwareMonitor's built-in web server. Returns $null when it is
    # not running or its "Remote Web Server" option is off (the default).
    param([string]$Url = 'http://localhost:8085', [int]$TimeoutSec = 2)
    try {
        $tree = Invoke-RestMethod -Uri ($Url.TrimEnd('/') + '/data.json') -TimeoutSec $TimeoutSec -ErrorAction Stop
        $sensors = ConvertFrom-PCDoctorLhmTree $tree
        if ($sensors.Count -eq 0) { return $null }
        return $sensors
    } catch { return $null }
}

# Each graphics adapter's temperature and fan speed as Windows' own graphics
# kernel reports them (D3DKMTQueryAdapterInfo, KMTQAITYPE_ADAPTERPERFDATA, the
# source Task Manager shows; WDDM 2.4 or later). Needs no vendor tool, so it
# covers AMD and Intel cards. Only raw numbers are returned; the PowerShell
# side decides what counts as a reading. Never throws: on an old Windows, or
# outside Windows, the answer is just shorter or empty.
$script:GpuPerfSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class PCDoctorGpuPerf {
    [StructLayout(LayoutKind.Sequential)]
    struct D3DKMT_ENUMADAPTERS2 {
        public uint NumAdapters;
        public IntPtr pAdapters;          // D3DKMT_ADAPTERINFO[], 20 bytes each
    }

    [StructLayout(LayoutKind.Sequential)]
    struct D3DKMT_QUERYADAPTERINFO {
        public uint hAdapter;
        public int Type;
        public IntPtr pPrivateDriverData;
        public uint PrivateDriverDataSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct D3DKMT_CLOSEADAPTER {
        public uint hAdapter;
    }

    [DllImport("gdi32.dll")]
    static extern int D3DKMTEnumAdapters2(ref D3DKMT_ENUMADAPTERS2 info);
    [DllImport("gdi32.dll")]
    static extern int D3DKMTQueryAdapterInfo(ref D3DKMT_QUERYADAPTERINFO info);
    [DllImport("gdi32.dll")]
    static extern int D3DKMTCloseAdapter(ref D3DKMT_CLOSEADAPTER info);

    const int KMTQAITYPE_ADAPTERPERFDATA = 62;
    const int ADAPTERINFO_SIZE = 20;      // hAdapter, LUID (low, high), NumOfSources, BOOL
    const int PERFDATA_SIZE = 64;
    const int PERFDATA_FAN_RPM = 48;
    const int PERFDATA_TEMPERATURE = 56;  // deci-Celsius
    const int MAX_ADAPTERS = 64;

    public class Adapter {
        public uint LuidLow;
        public int LuidHigh;              // matches the GPU engine counters; not stored
        public int Status;                // NTSTATUS of the perfdata query, 0 = success
        public long TemperatureDeciC;     // raw; 0 = the driver gave none
        public long FanRpm;               // raw; 0 = the driver gave none
    }

    public static List<Adapter> Read() {
        var result = new List<Adapter>();
        var handles = new List<uint>();
        IntPtr list = IntPtr.Zero;
        try {
            var enumInfo = new D3DKMT_ENUMADAPTERS2();
            if (D3DKMTEnumAdapters2(ref enumInfo) != 0) return result;
            uint count = enumInfo.NumAdapters;
            if (count == 0 || count > MAX_ADAPTERS) return result;
            list = Marshal.AllocHGlobal((int)count * ADAPTERINFO_SIZE);
            for (int b = 0; b < (int)count * ADAPTERINFO_SIZE; b++) Marshal.WriteByte(list, b, 0);
            enumInfo.NumAdapters = count;
            enumInfo.pAdapters = list;
            if (D3DKMTEnumAdapters2(ref enumInfo) != 0) return result;
            uint filled = Math.Min(enumInfo.NumAdapters, count);
            for (int i = 0; i < (int)filled; i++) {
                int at = i * ADAPTERINFO_SIZE;
                uint handle = (uint)Marshal.ReadInt32(list, at);
                handles.Add(handle);
                var adapter = new Adapter();
                adapter.LuidLow = (uint)Marshal.ReadInt32(list, at + 4);
                adapter.LuidHigh = Marshal.ReadInt32(list, at + 8);
                adapter.Status = -1;
                IntPtr perf = IntPtr.Zero;
                try {
                    perf = Marshal.AllocHGlobal(PERFDATA_SIZE);
                    for (int b = 0; b < PERFDATA_SIZE; b++) Marshal.WriteByte(perf, b, 0);   // PhysicalAdapterIndex = 0
                    var query = new D3DKMT_QUERYADAPTERINFO();
                    query.hAdapter = handle;
                    query.Type = KMTQAITYPE_ADAPTERPERFDATA;
                    query.pPrivateDriverData = perf;
                    query.PrivateDriverDataSize = PERFDATA_SIZE;
                    adapter.Status = D3DKMTQueryAdapterInfo(ref query);
                    if (adapter.Status == 0) {
                        adapter.TemperatureDeciC = (uint)Marshal.ReadInt32(perf, PERFDATA_TEMPERATURE);
                        adapter.FanRpm = (uint)Marshal.ReadInt32(perf, PERFDATA_FAN_RPM);
                    }
                } catch (Exception) {
                } finally {
                    if (perf != IntPtr.Zero) Marshal.FreeHGlobal(perf);
                }
                result.Add(adapter);
            }
        } catch (Exception) {
        } finally {
            foreach (uint handle in handles) {
                try { var close = new D3DKMT_CLOSEADAPTER(); close.hAdapter = handle; D3DKMTCloseAdapter(ref close); } catch (Exception) { }
            }
            if (list != IntPtr.Zero) Marshal.FreeHGlobal(list);
        }
        return result;
    }
}
'@

function ConvertTo-PCDoctorGpuLuidKey {
    # One form for an adapter's LUID, as the GPU engine counters write it
    # (pid_1234_luid_0x00000000_0x0000D1A5_phys_0_eng_0_engtype_3D):
    # 0x{HighPart:X8}_0x{LowPart:X8}. Takes either the two parts or the
    # "0x..._0x..." text from a counter name. Used only for matching; never stored.
    param([object]$High, [object]$Low)
    if ($High -is [string] -and $null -eq $Low) {
        if ($High -notmatch '^(?:luid_)?0x([0-9A-Fa-f]{1,8})_0x([0-9A-Fa-f]{1,8})$') { return $null }
        $highPart = [Convert]::ToUInt32($Matches[1], 16)
        $lowPart = [Convert]::ToUInt32($Matches[2], 16)
    } else {
        if ($null -eq $High -or $null -eq $Low) { return $null }
        $highPart = [uint32]([int64]$High -band 0xFFFFFFFFL)
        $lowPart = [uint32]([int64]$Low -band 0xFFFFFFFFL)
    }
    return ('0x{0:X8}_0x{1:X8}' -f $highPart, $lowPart)
}

function ConvertTo-PCDoctorGpuPerfReading {
    # Raw D3DKMT numbers -> readings. A driver that does not fill a field gives
    # 0; a temperature over 150 C is not a real one either.
    param($Adapter)
    $reading = [ordered]@{ key = $null; temperature_c = $null; fan_rpm = $null }
    if ($null -eq $Adapter) { return $reading }
    $reading.key = ConvertTo-PCDoctorGpuLuidKey $Adapter.LuidHigh $Adapter.LuidLow
    if ($null -ne $Adapter.Status -and [int]$Adapter.Status -ne 0) { return $reading }
    $deci = [double]$Adapter.TemperatureDeciC
    if ($deci -gt 0 -and $deci -le 1500) { $reading.temperature_c = $deci / 10.0 }
    $fan = [double]$Adapter.FanRpm
    if ($fan -gt 0 -and $fan -lt 100000) { $reading.fan_rpm = $fan }
    return $reading
}

function Select-PCDoctorBusiestGpuKey {
    # The adapter with the highest 3D load, by LUID key. $null when there is
    # no clear one (no LUIDs in the counter names, or a tie - often all 0).
    param([hashtable]$LoadByAdapter)
    if (-not $LoadByAdapter -or $LoadByAdapter.Count -eq 0) { return $null }
    $best = $null
    $bestLoad = $null
    $tie = $false
    foreach ($key in $LoadByAdapter.Keys) {
        $load = [double]$LoadByAdapter[$key]
        if ($null -eq $bestLoad -or $load -gt $bestLoad) { $best = $key; $bestLoad = $load; $tie = $false }
        elseif ($load -eq $bestLoad) { $tie = $true }
    }
    if ($tie -or -not (ConvertTo-PCDoctorGpuLuidKey ([string]$best))) { return $null }
    return (ConvertTo-PCDoctorGpuLuidKey ([string]$best))
}

function Select-PCDoctorGpuPerfReading {
    # Which adapter's D3DKMT reading belongs in the sample: the busiest
    # adapter's, when it can be matched by LUID (even if it gave no
    # temperature - another adapter's would be the wrong GPU); otherwise the
    # one adapter that reports a temperature; otherwise none.
    param([object[]]$Readings, [string]$BusiestKey)
    $readings = @($Readings | Where-Object { $_ })
    if ($BusiestKey) {
        foreach ($reading in $readings) {
            if ($reading.key -and $reading.key -eq $BusiestKey) {
                if ($null -eq $reading.temperature_c -and $null -eq $reading.fan_rpm) { return $null }
                return $reading
            }
        }
    }
    $withTemperature = @($readings | Where-Object { $null -ne $_.temperature_c })
    if ($withTemperature.Count -eq 1) { return $withTemperature[0] }
    return $null
}

function Get-PCDoctorGpuPerf {
    # Every adapter's D3DKMT reading (see $script:GpuPerfSource). Empty when
    # Windows gives none. The C# is compiled once; if that fails it is not
    # tried again for every sample.
    if ($script:GpuPerfUnavailable) { return @() }
    try {
        if (-not ('PCDoctorGpuPerf' -as [type])) { Add-PCDoctorType -Source $script:GpuPerfSource }
        $adapters = @([PCDoctorGpuPerf]::Read())
    } catch {
        $script:GpuPerfUnavailable = $true
        return @()
    }
    $readings = foreach ($adapter in $adapters) { ConvertTo-PCDoctorGpuPerfReading $adapter }
    return @($readings)
}

function Get-PCDoctorNvidiaSmiCandidates {
    # Where nvidia-smi can be: System32 (which only administrators can
    # change), the NVIDIA display driver's folder in the driver store (also
    # administrators only), and - only when not elevated - the PATH.
    param([switch]$Elevated)
    $candidates = @()
    $windows = Get-PCDoctorWindowsFolder
    if ($windows) {
        $system = Join-Path $windows 'System32\nvidia-smi.exe'
        if (Test-Path -LiteralPath $system -PathType Leaf) { $candidates += $system }
        $store = Join-Path $windows 'System32\DriverStore\FileRepository'
        $candidates += @(Get-ChildItem -LiteralPath $store -Directory -Filter 'nv_dispi.inf_*' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending |
                ForEach-Object { Join-Path $_.FullName 'nvidia-smi.exe' } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    }
    if (-not $Elevated) {
        $command = Get-Command 'nvidia-smi.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { $candidates += $command.Source }
    }
    return $candidates
}

function Test-PCDoctorNvidiaSigned {
    # Signed by NVIDIA - or, as NVIDIA's current drivers ship it, signed
    # through Microsoft's hardware program (WHQL catalog) with NVIDIA named
    # in the file's own version information.
    param([string]$Path)
    if (Test-PCDoctorSignedBy -Path $Path -Publisher 'NVIDIA Corporation') { return $true }
    if (-not (Test-PCDoctorSignedBy -Path $Path -Publisher 'Microsoft Windows Hardware Compatibility Publisher')) { return $false }
    try { return ([string](Get-Item -LiteralPath $Path).VersionInfo.CompanyName) -match '^\s*NVIDIA Corporation\s*$' } catch { return $false }
}

function Find-PCDoctorNvidiaSmi {
    # The first nvidia-smi that passes the signature check, or $null.
    param(
        [switch]$Elevated,
        [scriptblock]$IsTrusted = { param($file) Test-PCDoctorNvidiaSigned -Path $file },
        [string[]]$Candidates
    )
    if (-not $PSBoundParameters.ContainsKey('Candidates')) { $Candidates = Get-PCDoctorNvidiaSmiCandidates -Elevated:$Elevated }
    foreach ($candidate in @($Candidates)) {
        if (& $IsTrusted $candidate) { return $candidate }
    }
    return $null
}

function Get-PCDoctorNvidiaSmiReport {
    # One line per place nvidia-smi was looked for, with its signature, for
    # the log when none was used. Paths are under the Windows folder.
    param([switch]$Elevated)
    $candidates = @(Get-PCDoctorNvidiaSmiCandidates -Elevated:$Elevated)
    if ($candidates.Count -eq 0) { return @('not found in System32, the driver store' + $(if ($Elevated) { '' } else { ' or the PATH' })) }
    $lines = foreach ($candidate in $candidates) {
        $status = 'unknown'; $subject = ''; $company = ''
        try {
            $signature = Get-AuthenticodeSignature -LiteralPath $candidate -ErrorAction Stop
            $status = [string]$signature.Status
            if ($signature.SignerCertificate) { $subject = [string]$signature.SignerCertificate.Subject }
        } catch { $status = 'could not be checked' }
        try { $company = [string](Get-Item -LiteralPath $candidate).VersionInfo.CompanyName } catch { }
        Protect-PCDoctorText -Text ('{0}: signature {1} ({2}); company "{3}"' -f $candidate, $status, $subject, $company) -MaxLength 300
    }
    return @($lines)
}

function ConvertFrom-PCDoctorProcessorInfo {
    # Windows' "Processor Information" counters (instances of
    # Win32_PerfFormattedData_Counters_ProcessorInformation) -> the CPU columns
    # of sensors.csv: load, speed relative to rated speed, clock, and the
    # busiest core. Pure, so it is tested without hardware. Given only the
    # _Total instance, the busiest core stays empty.
    param([object[]]$Items)
    $cpu = @{ cpu_load_pct = $null; cpu_perf_pct = $null; cpu_clock_mhz = $null; cpu_core_max_load_pct = $null }
    $coreMax = $null
    foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        $load = $null
        if ($null -ne $item.PercentProcessorUtility) { $load = [double]$item.PercentProcessorUtility }
        elseif ($null -ne $item.PercentProcessorTime) { $load = [double]$item.PercentProcessorTime }
        if ($null -ne $load) { $load = [math]::Min(100.0, $load) }
        if ($item.Name -eq '_Total') {
            $cpu['cpu_load_pct'] = $load
            if ($null -ne $item.PercentProcessorPerformance -and [double]$item.PercentProcessorPerformance -gt 0) {
                $cpu['cpu_perf_pct'] = [double]$item.PercentProcessorPerformance
            }
            $frequency = $null
            try { $frequency = $item.ActualFrequency } catch { }
            if ($null -ne $frequency -and [double]$frequency -gt 0) { $cpu['cpu_clock_mhz'] = [double]$frequency }
        } elseif ($item.Name -notmatch '_Total$' -and $null -ne $load) {
            if ($null -eq $coreMax -or $load -gt $coreMax) { $coreMax = $load }
        }
    }
    $cpu['cpu_core_max_load_pct'] = $coreMax
    return $cpu
}

# The columns Get-PCDoctorWindowsCpuReading can give. Everything else a
# LibreHardwareMonitor sample lacks (the GPU hot spot, for one) Windows has no
# counter for, or only a slower one.
$script:WindowsCpuColumns = @('cpu_load_pct', 'cpu_perf_pct', 'cpu_clock_mhz')
function Get-PCDoctorWindowsCpuColumns { , $script:WindowsCpuColumns }

function Get-PCDoctorWindowsCpuReading {
    # The cheap per-second Windows reading used next to LibreHardwareMonitor:
    # only the _Total instance of the same "Processor Information" class the
    # Windows-only path reads (one object, not one per core), and nothing
    # else - no memory, GPU or nvidia-smi query. Gives the CPU speed relative
    # to its rated speed ("% Processor Performance"), which LibreHardwareMonitor
    # has no sensor for, plus load and clock as a fallback.
    $items = Get-PCDoctorCim -ClassName 'Win32_PerfFormattedData_Counters_ProcessorInformation' -Filter "Name = '_Total'"
    $cpu = ConvertFrom-PCDoctorProcessorInfo -Items $items
    $reading = @{}
    foreach ($column in $script:WindowsCpuColumns) { $reading[$column] = $cpu[$column] }
    return $reading
}

function Test-PCDoctorSampleNeeds {
    # True when the sample leaves at least one of $Columns empty, so a
    # fallback reading is worth taking. A missing sample needs everything.
    param([hashtable]$Sample, [string[]]$Columns)
    if ($null -eq $Sample) { return $true }
    foreach ($column in @($Columns)) {
        if (-not $Sample.ContainsKey($column) -or $null -eq $Sample[$column]) { return $true }
    }
    return $false
}

function Merge-PCDoctorSample {
    # One sensors.csv row from two readings of the same second: every value
    # $Sample has is kept as it is, and only its empty columns are filled from
    # $Fallback. Used to add Windows' counters to LibreHardwareMonitor's
    # sensors without ever replacing one of LibreHardwareMonitor's readings.
    # Returns a new hashtable with every sensors.csv column; FilledFrom lists
    # the columns that came from $Fallback (for the log).
    param([hashtable]$Sample, [hashtable]$Fallback)
    $merged = @{}
    $filled = New-Object System.Collections.Generic.List[string]
    foreach ($column in $script:SensorColumns) {
        $value = $null
        if ($Sample -and $Sample.ContainsKey($column)) { $value = $Sample[$column] }
        if ($null -eq $value -and $Fallback -and $Fallback.ContainsKey($column) -and $null -ne $Fallback[$column]) {
            $value = $Fallback[$column]
            $filled.Add($column)
        }
        $merged[$column] = $value
    }
    return @{ Sample = $merged; FilledFrom = $filled.ToArray() }
}

function Get-PCDoctorWindowsSample {
    # Readings Windows can give without any extra tool: CPU load and speed, RAM
    # use, GPU load, and on AMD and Intel cards the GPU temperature (and fan)
    # from Windows' own adapter counters - and, with an NVIDIA card, its
    # temperature, power and memory from nvidia-smi. No CPU temperature: Windows has no reliable source
    # for it, which is why LibreHardwareMonitor is recommended.
    # CIM classes are used instead of Get-Counter because performance counter
    # names are translated on a non-English Windows and these are not.
    param([string]$NvidiaSmi)
    $sample = @{}
    foreach ($column in $script:SensorColumns) { $sample[$column] = $null }

    $processors = Get-PCDoctorCim -ClassName 'Win32_PerfFormattedData_Counters_ProcessorInformation'
    $cpu = ConvertFrom-PCDoctorProcessorInfo -Items $processors
    foreach ($column in @($cpu.Keys)) { $sample[$column] = $cpu[$column] }

    $os = (Get-PCDoctorCim -ClassName 'Win32_OperatingSystem') | Select-Object -First 1
    if ($os -and $os.TotalVisibleMemorySize -gt 0) {
        $sample['ram_used_pct'] = 100.0 * (1.0 - ([double]$os.FreePhysicalMemory / [double]$os.TotalVisibleMemorySize))
    }

    $gotGpu = $false
    $byAdapter = @{}
    if ($NvidiaSmi) {
        try {
            # Run from System32, never from the folder the collector started in.
            $system = Get-PCDoctorSystemFolder
            if ($system) { Push-Location -LiteralPath $system }
            try {
                $line = (& $NvidiaSmi '--query-gpu=temperature.gpu,utilization.gpu,power.draw,memory.used,memory.total' '--format=csv,noheader,nounits' 2>$null | Select-Object -First 1)
            } finally { if ($system) { Pop-Location } }
            if ($line) {
                $parts = @(([string]$line).Split(',') | ForEach-Object { ConvertTo-PCDoctorNumber $_ })
                if ($parts.Count -ge 5) {
                    $sample['gpu_temp_c'] = $parts[0]
                    $sample['gpu_load_pct'] = $parts[1]
                    $sample['gpu_power_w'] = $parts[2]
                    if ($null -ne $parts[3] -and $null -ne $parts[4] -and $parts[4] -gt 0) {
                        $sample['gpu_vram_used_pct'] = [math]::Min(100.0, 100.0 * $parts[3] / $parts[4])
                    }
                    $gotGpu = ($null -ne $parts[1])
                }
            }
        } catch { }
    }
    if (-not $gotGpu) {
        # Task Manager's GPU figure: the busiest adapter's 3D engines, summed
        # over every process using them.
        $engines = Get-PCDoctorCim -ClassName 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine' -Filter "Name LIKE '%engtype_3D%'"
        if ($engines.Count -gt 0) {
            foreach ($engine in $engines) {
                $adapter = 'gpu'
                if ($engine.Name -match 'luid_(0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+)') { $adapter = $Matches[1] }
                if (-not $byAdapter.ContainsKey($adapter)) { $byAdapter[$adapter] = 0.0 }
                $byAdapter[$adapter] += [double]$engine.UtilizationPercentage
            }
            $busiest = ($byAdapter.Values | Measure-Object -Maximum).Maximum
            $sample['gpu_load_pct'] = [math]::Min(100.0, [double]$busiest)
        }
    }
    if ($null -eq $sample['gpu_temp_c'] -and -not $gotGpu) {
        # No NVIDIA card, or nvidia-smi gave nothing: Windows' own adapter
        # counters (Task Manager's GPU temperature), which AMD and Intel
        # drivers fill. Skipped when nvidia-smi gave a load but no
        # temperature: the load is then from a card no LUID is known for.
        $reading = Select-PCDoctorGpuPerfReading -Readings (Get-PCDoctorGpuPerf) -BusiestKey (Select-PCDoctorBusiestGpuKey $byAdapter)
        if ($reading) {
            $sample['gpu_temp_c'] = $reading.temperature_c
            if ($null -eq $sample['gpu_fan_rpm']) { $sample['gpu_fan_rpm'] = $reading.fan_rpm }
        }
    }
    return $sample
}

function Select-PCDoctorDrawingProcess {
    # Which program is drawing with the GPU? From Windows' GPU engine counters
    # (instance names like pid_46056_luid_0x00000000_0x0000D1A5_phys_0_eng_0_engtype_3D):
    # the 3D use of each process id, summed over its engines. Programs under
    # the limit, Windows shell processes and game launchers are left out. The
    # result is @{ name; pct; in_front }, or $null: the program owning the
    # foreground window when it is one of those drawing (in_front $true),
    # otherwise the busiest of them (in_front $false, or $null when the
    # foreground window is not known). A game capped at 60 fps can sit at 5%
    # GPU load and still be drawing, which the load figures miss.
    # ProcessNameOf maps a process id to its name (e.g. "GTA5.exe"), or $null.
    # ForegroundId: the process id owning the foreground window, or $null
    # when it could not be read. 0 (no window in front: a locked PC, a
    # session with no desktop) counts as not known (code review, 2026-12-08).
    # ForegroundName: that process's name; a drawing process with the same
    # name counts as in front too, since a browser draws in a GPU process
    # that does not own the window (code review, 2026-12-08).
    param([object[]]$Engines, [scriptblock]$ProcessNameOf, [double]$MinPct = 1.0, [object]$ForegroundId = $null,
        [string]$ForegroundName = '')
    $byPid = @{}
    foreach ($engine in @($Engines)) {
        if (-not $engine -or $null -eq $engine.Name -or $null -eq $engine.UtilizationPercentage) { continue }
        $engineName = [string]$engine.Name
        if ($engineName -notmatch 'engtype_3D') { continue }
        if ($engineName -notmatch '(?:^|_)pid_(\d+)_') { continue }
        $id = [int]$Matches[1]
        if (-not $byPid.ContainsKey($id)) { $byPid[$id] = 0.0 }
        $byPid[$id] += [double]$engine.UtilizationPercentage
    }
    if ($null -ne $ForegroundId -and [long]$ForegroundId -eq 0) { $ForegroundId = $null }
    $inFront = $(if ($null -eq $ForegroundId) { $null } else { $false })
    $best = $null
    foreach ($id in $byPid.Keys) {
        $pct = [math]::Min(100.0, [double]$byPid[$id])
        if ($pct -lt $MinPct) { continue }
        $name = $null
        try { $name = & $ProcessNameOf $id } catch { }
        if (-not $name) { continue }
        $name = [string]$name
        if (Test-PCDoctorNeverTheGame -Name $name) { continue }
        $front = ($null -ne $ForegroundId -and ([long]$id -eq [long]$ForegroundId -or
                ($ForegroundName -and $name -ieq $ForegroundName)))
        if ($best -and -not $front -and ($best.in_front -or $pct -le $best.pct)) { continue }
        if ($best -and $front -and $best.in_front -and $pct -le $best.pct) { continue }
        $best = @{ name = $name; pct = $pct; in_front = $(if ($front) { $true } else { $inFront }) }
    }
    return $best
}

function Get-PCDoctorDrawingProcess {
    # The live reading for Select-PCDoctorDrawingProcess. $null when Windows
    # has no GPU engine counters or nothing is drawing.
    $engines = Get-PCDoctorCim -ClassName 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine' -Filter "Name LIKE '%engtype_3D%'"
    if ($engines.Count -eq 0) { return $null }
    $nameOf = {
        param($ProcessId)
        $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if ($process) { return ($process.ProcessName + '.exe') }
        return $null
    }
    $foregroundId = Get-PCDoctorForegroundProcessId
    $foregroundName = ''
    if ($foregroundId) {
        try { $foregroundName = [string](& $nameOf $foregroundId) } catch { }
        # A Store app's window belongs to ApplicationFrameHost.exe, not to the
        # app that draws: which app is in front is then not known.
        if ($foregroundName -ieq 'applicationframehost.exe') { $foregroundId = $null; $foregroundName = '' }
    }
    return Select-PCDoctorDrawingProcess -Engines $engines -ForegroundId $foregroundId -ForegroundName $foregroundName -ProcessNameOf $nameOf
}

function Test-PCDoctorUnderLoad {
    # Is a game or stress test running? Asked before a capture starts, so an
    # idle PC is noticed in the first seconds and not after five minutes.
    # A game loads the GPU; a CPU stress test loads only the CPU, so either
    # counts. The limits sit well above the analyzer's "idle" line (median GPU
    # load under 15%) so a run that passes here is not called idle later.
    # A program drawing with the GPU counts whatever the load: a game capped
    # at 60 fps on a fast card sits at 5%. DrawingProcesses holds one entry per
    # reading (a Select-PCDoctorDrawingProcess result or $null); the program
    # must show in most readings, so one busy second does not count.
    # From 1.0.3 a drawing program must also own the foreground window in most
    # readings: the game is in front, not the console PC Doctor runs in or a
    # launcher (game_in_front). While a program draws behind another window,
    # the PC is not counted as busy whatever the load. When the foreground
    # window could not be read (in_front $null in every reading) it is not
    # held against the run. With nothing drawing, the loads decide (a CPU
    # stress test draws nothing).
    # Busy is $null when the PC gave no load reading at all: then nothing is
    # known and the capture should simply go ahead.
    param([object[]]$Samples, [double]$GpuLoadPct = 30.0, [double]$CpuLoadPct = 50.0, [object[]]$DrawingProcesses)
    $medians = @{}
    foreach ($column in @('gpu_load_pct', 'cpu_load_pct')) {
        $values = @(foreach ($sample in @($Samples)) {
                if ($sample -and $null -ne $sample[$column]) { [double]$sample[$column] }
            }) | Sort-Object
        $values = @($values)
        if ($values.Count -eq 0) { $medians[$column] = $null; continue }
        $middle = [int][math]::Floor($values.Count / 2)
        if ($values.Count % 2) { $medians[$column] = $values[$middle] }
        else { $medians[$column] = ($values[$middle - 1] + $values[$middle]) / 2.0 }
    }
    $busy = $null
    if ($null -ne $medians['gpu_load_pct'] -or $null -ne $medians['cpu_load_pct']) {
        $busy = (($null -ne $medians['gpu_load_pct'] -and $medians['gpu_load_pct'] -ge $GpuLoadPct) -or
            ($null -ne $medians['cpu_load_pct'] -and $medians['cpu_load_pct'] -ge $CpuLoadPct))
    }
    $drawing = $null
    $gameInFront = $null
    $readings = @($DrawingProcesses)
    $seen = @($readings | Where-Object { $_ })
    if ($seen.Count -gt 0 -and $seen.Count * 2 -gt $readings.Count) {
        $front = @($seen | Where-Object { $_.in_front -eq $true })
        $known = @($seen | Where-Object { $null -ne $_.in_front })
        $pickFrom = $(if ($front.Count -gt 0) { $front } else { $seen })
        foreach ($candidate in $pickFrom) { if (-not $drawing -or $candidate.pct -gt $drawing.pct) { $drawing = $candidate } }
        if ($known.Count -eq 0) {
            $busy = $true   # the foreground window is not known: as before 1.0.3
        } else {
            $gameInFront = ($front.Count * 2 -gt $readings.Count)
            # A CPU stress test draws nothing itself; a browser or video behind
            # it must not hold the capture back (code review, 2026-12-08). A
            # busy CPU with a quiet graphics card is that, not a game loading
            # behind this window, which keeps the graphics card busy too.
            $cpuStress = ($null -ne $medians['cpu_load_pct'] -and $medians['cpu_load_pct'] -ge $CpuLoadPct -and
                -not ($null -ne $medians['gpu_load_pct'] -and $medians['gpu_load_pct'] -ge $GpuLoadPct))
            $busy = ($gameInFront -or $cpuStress)
        }
    }
    return [ordered]@{
        busy = $busy; gpu_load_pct = $medians['gpu_load_pct']; cpu_load_pct = $medians['cpu_load_pct']
        drawing_process = $(if ($drawing) { $drawing.name } else { $null })
        drawing_3d_pct = $(if ($drawing) { [math]::Round([double]$drawing.pct, 1) } else { $null })
        game_in_front = $gameInFront
    }
}

function Format-PCDoctorLoad {
    # "GPU 3%, CPU 7%" for the messages about an idle PC.
    param($Verdict)
    $parts = @()
    if ($null -ne $Verdict.gpu_load_pct) { $parts += ('GPU {0:0}%' -f $Verdict.gpu_load_pct) }
    if ($null -ne $Verdict.cpu_load_pct) { $parts += ('CPU {0:0}%' -f $Verdict.cpu_load_pct) }
    $text = ($parts -join ', ')
    # Never the program's name: before the capture it is not known to be the
    # game, and other programs' names stay off the PC (review, 2026-11-30).
    if ($Verdict.drawing_process) {
        $where = $(if ($Verdict.game_in_front -eq $true) { ' in front' } elseif ($Verdict.game_in_front -eq $false) { ' behind another window' } else { '' })
        $text = 'a program drawing' + $where + $(if ($text) { ', ' + $text } else { '' })
    }
    return $text
}

function Format-PCDoctorWaitLine {
    # The line that keeps changing while the capture waits for the game, with
    # the time left, so the wait never looks stuck (owner's PC, 2026-12-08:
    # Enter was pressed because nothing seemed to move).
    param($Load, [double]$SecondsLeft)
    $left = [int][math]::Max(0, [math]::Ceiling($SecondsLeft))
    $what = $(if ($Load.game_in_front -eq $false) { 'the game in front' } else { 'your game' })
    $text = Format-PCDoctorLoad $Load
    return ('  Waiting for {0}{1} - {2}:{3:00} left' -f $what, $(if ($text) { ': ' + $text } else { '' }), [int][math]::Floor($left / 60), ($left % 60))
}

function Format-PCDoctorSensorRow {
    # One CSV line: elapsed seconds, then the columns in their fixed order.
    # Always a dot for decimals, whatever the Windows region settings are.
    param([double]$ElapsedSeconds, [hashtable]$Sample)
    $cells = New-Object System.Collections.Generic.List[string]
    $cells.Add($ElapsedSeconds.ToString('0.00', $script:Invariant))
    foreach ($column in $script:SensorColumns) {
        $value = $Sample[$column]
        if ($null -eq $value) { $cells.Add('') }
        else { $cells.Add(([double]$value).ToString('0.##', $script:Invariant)) }
    }
    return ($cells -join ',')
}

# sensors.csv ends with one more column, game_foreground, filled in only after
# the capture, once it is known which program was the game (see below). It is
# not in $script:SensorColumns because no sensor reads it.
function Get-PCDoctorSensorHeader { 'elapsed_s,' + ($script:SensorColumns -join ',') + ',game_foreground' }

# ------------------------------------------------- foreground window
# Was the game the window in front at each sample, or was the player
# alt-tabbed out? A gap in the frames means something else then. Only the
# process ID owning the foreground window is read during the capture; after it,
# each sample becomes 1 (the game), 0 (something else) or empty (unknown). The
# names of other programs are never stored.
$script:ForegroundSource = @'
using System;
using System.Runtime.InteropServices;

public static class PCDoctorForeground {
    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", SetLastError = true)]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    // The process owning the foreground window; 0 when no window is in front.
    public static long ProcessId() {
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero) { return 0; }
        uint processId;
        GetWindowThreadProcessId(window, out processId);
        return processId;
    }
}
'@

function Get-PCDoctorForegroundProcessId {
    # The process ID owning the foreground window (0 when none), or $null
    # when it cannot be read (not Windows, no desktop, compile failure). A
    # failed compile is not retried: this runs once per sample.
    if ($script:ForegroundUnavailable) { return $null }
    try {
        if (-not ('PCDoctorForeground' -as [type])) { Add-PCDoctorType -Source $script:ForegroundSource }
    } catch { $script:ForegroundUnavailable = $true; return $null }
    try { return [long][PCDoctorForeground]::ProcessId() } catch { return $null }
}

function ConvertTo-PCDoctorForegroundFlags {
    # One cell per sample: '1' when the game owned the foreground window, '0'
    # when another window (or none) did, '' when unknown. The game is known by
    # its process IDs (from PresentMon's rows) or, failing that, by its name:
    # then ProcessNameOf turns an ID into a name, which is compared here and
    # forgotten. With neither, every cell is ''.
    param(
        [object[]]$ProcessIds,
        [object[]]$TargetIds,
        [string]$TargetName,
        [scriptblock]$ProcessNameOf
    )
    $flags = New-Object System.Collections.Generic.List[string]
    $ids = @{}
    foreach ($id in @($TargetIds)) { if ($null -ne $id -and [long]$id -gt 0) { $ids[[long]$id] = $true } }
    $byName = ($ids.Count -eq 0 -and $TargetName -and $ProcessNameOf)
    $wanted = $(if ($TargetName) { $TargetName.Trim() -replace '(?i)\.exe$', '' } else { '' })
    $names = @{}
    foreach ($id in $ProcessIds) {
        if ($null -eq $id -or ($ids.Count -eq 0 -and -not $byName)) { $flags.Add(''); continue }
        $id = [long]$id
        if ($id -le 0) { $flags.Add('0'); continue }
        if ($ids.Count -gt 0) { $flags.Add($(if ($ids.ContainsKey($id)) { '1' } else { '0' })); continue }
        if (-not $names.ContainsKey($id)) {
            $name = $null
            try { $name = & $ProcessNameOf $id } catch { }
            $names[$id] = $(if ($name) { ([string]$name).Trim() -replace '(?i)\.exe$', '' } else { $null })
        }
        $name = $names[$id]
        if (-not $name) { $flags.Add('') }
        elseif ($name -ieq $wanted) { $flags.Add('1') }
        else { $flags.Add('0') }
    }
    $names.Clear()
    return , $flags.ToArray()
}

function Add-PCDoctorForegroundColumn {
    # Appends game_foreground to each sensors.csv data row (header excluded).
    # A missing flag (fewer flags than rows) is written as empty.
    param([string[]]$Rows, [string[]]$Flags)
    $result = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt @($Rows).Count; $i++) {
        $flag = $(if ($Flags -and $i -lt $Flags.Count -and $null -ne $Flags[$i]) { $Flags[$i] } else { '' })
        $result.Add($Rows[$i] + ',' + $flag)
    }
    return , $result.ToArray()
}

function Get-PCDoctorForegroundSummary {
    # The counts kept in the manifest as capture.foreground.
    param([string[]]$Flags)
    $known = @($Flags | Where-Object { $_ -eq '0' -or $_ -eq '1' }).Count
    $game = @($Flags | Where-Object { $_ -eq '1' }).Count
    return [ordered]@{ samples_known = $known; samples_game_foreground = $game }
}

# ------------------------------------------------- CPU temperature driver
# Windows offers no CPU temperature to a plain program. With the owner's
# agreement (docs/plan.md, 2026-11-17) the collector may, during a capture and
# only after asking, install PawnIO - a hardware-access driver signed by
# Microsoft's hardware program - read temperatures with LibreHardwareMonitorLib,
# and remove the driver again when the capture ends. This is the one thing the
# collector ever installs. Every file is checked against temperature-tools.json.

$script:PawnIOUninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO'
# Where a run notes that it installed PawnIO, so a later run can remove a
# driver left by a capture whose window was closed. In HKLM, which only
# administrators can write - not in a folder a standard user could create
# first or fill (review, 2026-11-30).
$script:PawnIOMarkerKey = 'HKLM:\SOFTWARE\PCDoctor'
$script:PawnIOMarkerValue = 'PawnIOInstalledByCollector'

function Set-PCDoctorPawnIOMarker {
    param([string]$Text)
    try {
        if (-not (Test-Path -LiteralPath $script:PawnIOMarkerKey)) { New-Item -Path $script:PawnIOMarkerKey -Force | Out-Null }
        New-ItemProperty -LiteralPath $script:PawnIOMarkerKey -Name $script:PawnIOMarkerValue -Value $Text -PropertyType String -Force | Out-Null
        return $true
    } catch { return $false }
}

function Test-PCDoctorPawnIOMarker {
    try { return $null -ne (Get-ItemProperty -LiteralPath $script:PawnIOMarkerKey -Name $script:PawnIOMarkerValue -ErrorAction Stop).($script:PawnIOMarkerValue) } catch { return $false }
}

function Clear-PCDoctorPawnIOMarker {
    try { Remove-ItemProperty -LiteralPath $script:PawnIOMarkerKey -Name $script:PawnIOMarkerValue -ErrorAction Stop } catch { }
}

function New-PCDoctorSecureFolder {
    # A new folder only Administrators and SYSTEM can open, created with that
    # access from the start (no window in which another user's program could
    # change what is put in it). Everything the collector runs or loads as
    # administrator is copied here, checked again, and used from here - never
    # from the user's Temp, a USB stick or Downloads (review, 2026-11-30).
    param([string]$Prefix = 'pcdoctor')
    $parent = Join-Path (Get-PCDoctorWindowsFolder) 'Temp'
    $path = Join-Path $parent ($Prefix + '-' + [guid]::NewGuid().ToString('N'))
    $security = New-Object System.Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $propagate = [System.Security.AccessControl.PropagationFlags]::None
    foreach ($sid in @('S-1-5-32-544', 'S-1-5-18')) {
        $identity = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', $inherit, $propagate, 'Allow')
        $security.AddAccessRule($rule)
    }
    $security.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    if (Test-Path -LiteralPath $path) { throw "the folder $path already exists" }
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [System.IO.FileSystemAclExtensions]::Create((New-Object System.IO.DirectoryInfo($path)), $security)
    } else {
        $null = [System.IO.Directory]::CreateDirectory($path, $security)
    }
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "the folder $path is a link" }
    return $path
}

function Copy-PCDoctorVerified {
    # Copies a file into a secure folder and checks the copy (its SHA-256 and,
    # if given, its signer). Returns the copy's path, or throws.
    param([string]$Path, [string]$Folder, [string]$Sha256, [string]$Publisher, [string]$Name)
    if (-not $Name) { $Name = Split-Path -Leaf $Path }
    if ($Name -notmatch '^[A-Za-z0-9._-]+$') { throw "not a file name: $Name" }
    $copy = Join-Path $Folder $Name
    Copy-Item -LiteralPath $Path -Destination $copy -Force
    if ($Sha256 -and -not (Test-PCDoctorFileHash -Path $copy -Sha256 $Sha256)) {
        Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue
        throw "$Name is not the pinned file"
    }
    if ($Publisher -and -not (Test-PCDoctorSignedBy -Path $copy -Publisher $Publisher)) {
        Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue
        throw "$Name does not carry a valid signature from $Publisher"
    }
    # A zip unzipped by Explorer marks every file as downloaded, and the copy
    # keeps that mark; .NET can then refuse to load the DLLs. The copy has
    # just been checked against its pin, so the mark can go.
    Unblock-File -LiteralPath $copy -ErrorAction SilentlyContinue
    return $copy
}

function Copy-PCDoctorTemperatureTools {
    # The checked PawnIO installer and libraries, copied into a secure folder
    # and checked again there. Returns @{ Installer; LibraryDir; Folder }.
    param($Tools)
    $folder = New-PCDoctorSecureFolder -Prefix 'pcdoctor-temp'
    try {
        $installer = Copy-PCDoctorVerified -Path $Tools.Installer -Folder $folder -Sha256 $Tools.InstallerSha256 -Publisher $Tools.Signer
        $libDir = Join-Path $folder 'lib'
        $null = New-Item -ItemType Directory -Path $libDir
        foreach ($library in $Tools.Libraries) {
            $null = Copy-PCDoctorVerified -Path (Join-Path $Tools.LibraryDir $library.Name) -Folder $libDir -Sha256 $library.Sha256
        }
        return [ordered]@{ Installer = $installer; LibraryDir = $libDir; Folder = $folder }
    } catch {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Test-PCDoctorFileHash {
    param([string]$Path, [string]$Sha256)
    if (-not $Path -or -not $Sha256 -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try { return ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Sha256.ToUpperInvariant()) } catch { return $false }
}

function Get-PCDoctorTemperatureTools {
    # The pinned PawnIO installer and LibreHardwareMonitorLib files next to the
    # collector. $null when any of them is missing or not the pinned file -
    # then none of them is used. Problem is set when the files are there but
    # the installer's signature is wrong.
    param(
        [string]$CollectorDir,
        [scriptblock]$IsTrusted = { param($file, $publisher) Test-PCDoctorSignedBy -Path $file -Publisher $publisher }
    )
    $pinFile = Join-Path $CollectorDir 'temperature-tools.json'
    if (-not (Test-Path -LiteralPath $pinFile)) { return $null }
    try { $pins = Get-Content -LiteralPath $pinFile -Raw | ConvertFrom-Json } catch { return $null }
    if (-not $pins.pawnio -or -not $pins.libraries) { return $null }
    $tools = Join-Path $CollectorDir 'tools'
    $installer = Join-Path $tools ([string]$pins.pawnio.file)
    if (-not (Test-PCDoctorFileHash -Path $installer -Sha256 ([string]$pins.pawnio.sha256))) { return $null }
    $libDir = Join-Path $tools 'lhm'
    $libraries = @()
    foreach ($library in @($pins.libraries)) {
        $name = (([string]$library.dll) -split '/')[-1]
        if (-not (Test-PCDoctorFileHash -Path (Join-Path $libDir $name) -Sha256 ([string]$library.dll_sha256))) { return $null }
        $libraries += [ordered]@{ Name = $name; Sha256 = [string]$library.dll_sha256 }
    }
    $result = [ordered]@{
        Installer = $installer; InstallerSha256 = [string]$pins.pawnio.sha256; Signer = [string]$pins.pawnio.signer
        LibraryDir = $libDir; Libraries = $libraries; Version = [string]$pins.pawnio.version; Problem = $null
    }
    if (-not (& $IsTrusted $installer ([string]$pins.pawnio.signer))) {
        $result.Problem = "The PawnIO installer does not carry a valid signature from $($pins.pawnio.signer), so it was not used and there is no CPU temperature in this run."
    }
    return $result
}

function Test-PCDoctorPawnIOInstalled { Test-Path -LiteralPath $script:PawnIOUninstallKey }

function Get-PCDoctorPawnIOInf {
    # The published name (oemNN.inf) of PawnIO's driver package, for removal.
    $driver = @(Get-PCDoctorCim -ClassName 'Win32_PnPSignedDriver' -Filter "DeviceName = 'PawnIO'") | Select-Object -First 1
    if ($driver -and ([string]$driver.InfName) -match '^oem\d+\.inf$') { return [string]$driver.InfName }
    return $null
}

function Get-PCDoctorPawnIOLeftovers {
    # What of PawnIO is still on this PC. Locale-independent checks only:
    # registry, folders, the service and the device.
    $left = [ordered]@{
        registered    = (Test-PCDoctorPawnIOInstalled)
        folder        = (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'PawnIO'))
        service       = [bool](Get-Service -Name 'PawnIO' -ErrorAction SilentlyContinue)
        driver_store  = [bool](Get-ChildItem -LiteralPath (Join-Path (Get-PCDoctorWindowsFolder) 'System32\DriverStore\FileRepository') -Directory -Filter 'pawnio.inf_*' -ErrorAction SilentlyContinue)
        device        = $false
    }
    try { $left.device = [bool](Get-PnpDevice -InstanceId 'ROOT\PAWNIO\0000' -ErrorAction Stop) } catch { }
    $left.clean = -not ($left.registered -or $left.folder -or $left.service -or $left.driver_store -or $left.device)
    return $left
}

function Install-PCDoctorPawnIO {
    # Installs PawnIO silently and notes that PC Doctor did it, so a later run
    # can remove it if this one is cut short. Returns the driver package name
    # (needed for removal) or $null when the install failed.
    param([string]$Installer)
    # Noted BEFORE the installer starts: if the window is closed or Ctrl+C
    # comes while it runs, the next run still knows to remove it (review,
    # 2026-11-30).
    $null = Set-PCDoctorPawnIOMarker -Text ('installing {0}' -f (Get-Date).ToString('s'))
    try {
        $null = Start-Process -FilePath $Installer -ArgumentList '-install', '-silent' -WorkingDirectory (Split-Path -Parent $Installer) -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
    } catch { return $null }
    if (-not (Test-PCDoctorPawnIOInstalled)) { return $null }
    $inf = Get-PCDoctorPawnIOInf
    $null = Set-PCDoctorPawnIOMarker -Text ('installed {0}; package {1}' -f (Get-Date).ToString('s'), $inf)
    if ($inf) { return $inf }
    return 'unknown'
}

function Uninstall-PCDoctorPawnIO {
    # PawnIO's own uninstaller, then what it was seen to leave behind on
    # Windows Server 2025 (2026-11-24): the device, the driver package in the
    # driver store and a stopped service. Returns what is left.
    param([string]$Installer, [string]$Inf)
    if (-not $Inf -or $Inf -eq 'unknown') { $Inf = Get-PCDoctorPawnIOInf }
    if ($Installer -and (Test-Path -LiteralPath $Installer)) {
        try { Start-Process -FilePath $Installer -ArgumentList '-uninstall', '-silent' -WorkingDirectory (Split-Path -Parent $Installer) -Wait -WindowStyle Hidden -ErrorAction Stop } catch { }
    } elseif (Test-PCDoctorPawnIOInstalled) {
        $folder = [string](Get-ItemProperty -LiteralPath $script:PawnIOUninstallKey -Name InstallLocation -ErrorAction SilentlyContinue).InstallLocation
        $uninstaller = $(if ($folder) { Join-Path $folder 'uninstall.exe' })
        if ($uninstaller -and (Test-Path -LiteralPath $uninstaller) -and (Test-PCDoctorSignedBy -Path $uninstaller -Publisher 'namazso')) {
            try { Start-Process -FilePath $uninstaller -ArgumentList '-uninstall', '-silent' -WorkingDirectory $folder -Wait -WindowStyle Hidden -ErrorAction Stop } catch { }
        }
    }
    Start-Sleep -Seconds 2
    try { if (Get-PnpDevice -InstanceId 'ROOT\PAWNIO\0000' -ErrorAction Stop) { Invoke-PCDoctorSystemTool -Name 'pnputil.exe' -ArgumentList '/remove-device', 'ROOT\PAWNIO\0000' | Out-Null } } catch { }
    if ($Inf -match '^oem\d+\.inf$') { Invoke-PCDoctorSystemTool -Name 'pnputil.exe' -ArgumentList '/delete-driver', $Inf, '/uninstall', '/force' | Out-Null }
    if (Get-Service -Name 'PawnIO' -ErrorAction SilentlyContinue) {
        Invoke-PCDoctorSystemTool -Name 'sc.exe' -ArgumentList 'stop', 'PawnIO' | Out-Null
        Invoke-PCDoctorSystemTool -Name 'sc.exe' -ArgumentList 'delete', 'PawnIO' | Out-Null
    }
    Start-Sleep -Seconds 1
    $left = Get-PCDoctorPawnIOLeftovers
    if ($left.clean) { Clear-PCDoctorPawnIOMarker }
    return $left
}

function Test-PCDoctorPawnIOLeftBehind {
    # A capture cut short (the window closed) leaves the driver PC Doctor
    # installed. True when the marker says so and PawnIO is still there.
    return ((Test-PCDoctorPawnIOMarker) -and -not (Get-PCDoctorPawnIOLeftovers).clean)
}

# LibreHardwareMonitorLib runs in its own Windows PowerShell 5.1 process: its
# libraries are built for .NET Framework, and the driver handle it holds is
# closed for certain when that process ends, before the driver is removed. It
# writes every sensor, once a second, in the shape of LibreHardwareMonitor's
# web server, so ConvertTo-PCDoctorSample reads it unchanged.
$script:LhmReaderScript = @'
param([string]$LibDir, [string]$OutFile, [string]$StopFile, [int]$ParentId)
$ErrorActionPreference = 'Stop'
trap {
    # Why the reader stopped, for the collector's log.
    $text = $_.Exception.GetType().FullName + ': ' + $_.Exception.Message
    $inner = $_.Exception.InnerException
    while ($inner) { $text += ' <- ' + $inner.GetType().FullName + ': ' + $inner.Message; $inner = $inner.InnerException }
    if ($_.Exception -is [System.Reflection.ReflectionTypeLoadException]) {
        $text += ' | ' + (($_.Exception.LoaderExceptions | ForEach-Object { $_.Message } | Select-Object -Unique -First 3) -join ' | ')
    }
    if ($_.InvocationInfo) { $text += ' (line ' + $_.InvocationInfo.ScriptLineNumber + ': ' + $_.InvocationInfo.Line.Trim() + ')' }
    [System.IO.File]::WriteAllText($OutFile + '.error', $text)
    exit 1
}
# Compile in this admin-only folder, not the user's %TEMP% (security review,
# 2026-12-09; see Add-PCDoctorType): Windows PowerShell 5.1 writes the DLL to
# TEMP and loads it from there.
$env:TMP = Split-Path -Parent $PSCommandPath
$env:TEMP = $env:TMP
Add-Type -TypeDefinition @"
using System; using System.IO; using System.Reflection;
public static class PCDoctorLhmResolver {
    public static string Dir;
    public static void Enable() {
        AppDomain.CurrentDomain.AssemblyResolve += delegate(object sender, ResolveEventArgs e) {
            string file = Path.Combine(Dir, new AssemblyName(e.Name).Name + ".dll");
            return File.Exists(file) ? Assembly.LoadFrom(file) : null;
        };
    }
}
"@
[PCDoctorLhmResolver]::Dir = $LibDir
[PCDoctorLhmResolver]::Enable()
Add-Type -Path (Join-Path $LibDir 'LibreHardwareMonitorLib.dll')
$computer = New-Object LibreHardwareMonitor.Hardware.Computer
$computer.IsCpuEnabled = $true
$computer.Open()
# The CPU first, then each other group on its own: one that fails on this
# hardware (seen on GitHub's VM, 2026-11-24) must not cost the CPU reading.
$skipped = @()
foreach ($group in @('IsGpuEnabled', 'IsMemoryEnabled')) {
    try { $computer.$group = $true } catch { $skipped += $group + ': ' + $_.Exception.Message }
}
if ($skipped) { [System.IO.File]::WriteAllText($OutFile + '.skipped', ($skipped -join ' | ')) }
$deadline = (Get-Date).AddHours(3)
try {
    while (-not (Test-Path -LiteralPath $StopFile) -and (Get-Date) -lt $deadline) {
        if ($ParentId -and -not (Get-Process -Id $ParentId -ErrorAction SilentlyContinue)) { break }
        $sensors = New-Object System.Collections.Generic.List[object]
        $stack = New-Object System.Collections.Generic.Stack[object]
        foreach ($hardware in $computer.Hardware) { $stack.Push($hardware) }
        while ($stack.Count -gt 0) {
            $hardware = $stack.Pop()
            try { $hardware.Update() } catch { continue }
            foreach ($sub in $hardware.SubHardware) { $stack.Push($sub) }
            foreach ($sensor in $hardware.Sensors) {
                try {
                    $value = $null
                    if ($null -ne $sensor.Value) { $value = [math]::Round([double]$sensor.Value, 2) }
                    # Hardware and Kind (from 1.0.9): the part's name and type, for the
                    # monitor's full sensor list. Captures ignore them.
                    $sensors.Add([pscustomobject]@{ SensorId = $sensor.Identifier.ToString(); Type = [string]$sensor.SensorType; Text = [string]$sensor.Name; Value = $value; Hardware = [string]$hardware.Name; Kind = [string]$hardware.HardwareType })
                } catch { }
            }
        }
        $temp = $OutFile + '.tmp'
        # ToArray, not @(): Windows PowerShell 5.1 throws "Argument types do not
        # match" for @() around a generic list here (GitHub's runner, 2026-11-24).
        [System.IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $sensors.ToArray() -Depth 3 -Compress))
        # The collector may be reading the file this moment: skip this tick
        # instead of stopping (review, 2026-11-30).
        try { [System.IO.File]::Copy($temp, $OutFile, $true) } catch { }
        Start-Sleep -Milliseconds 900
    }
} finally { $computer.Close() }
'@

function Start-PCDoctorLhmReader {
    # Starts the reader process; returns where it writes, or $null.
    # $Folder is a secure folder (New-PCDoctorSecureFolder) holding the
    # checked libraries in lib\; the script and its output go there too.
    param([string]$LibraryDir, [string]$Folder)
    $work = Join-Path $Folder 'reader'
    try {
        $null = New-Item -ItemType Directory -Path $work
        $scriptPath = Join-Path $work 'reader.ps1'
        [System.IO.File]::WriteAllText($scriptPath, $script:LhmReaderScript, (New-Object System.Text.UTF8Encoding($false)))
        $reader = [ordered]@{ Dir = $work; OutFile = (Join-Path $work 'sensors.json'); StopFile = (Join-Path $work 'stop'); Process = $null }
        $windowsPowerShell = Join-Path (Get-PCDoctorSystemFolder) 'WindowsPowerShell\v1.0\powershell.exe'
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $scriptPath),
            '-LibDir', ('"{0}"' -f $LibraryDir), '-OutFile', ('"{0}"' -f $reader.OutFile), '-StopFile', ('"{0}"' -f $reader.StopFile), '-ParentId', [string]$PID)
        $reader.Process = Start-Process -FilePath $windowsPowerShell -ArgumentList $arguments -WorkingDirectory $work -PassThru -WindowStyle Hidden -ErrorAction Stop
        $null = $reader.Process.Handle   # keeps the exit code readable after it ends
        return $reader
    } catch {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        return $null
    }
}

function Get-PCDoctorLhmReaderSensors {
    # The reader's latest sensors, or $null when it has written nothing fresh.
    param($Reader, [double]$MaxAgeSeconds = 10)
    if (-not $Reader -or -not (Test-Path -LiteralPath $Reader.OutFile)) { return $null }
    try {
        $age = ((Get-Date) - (Get-Item -LiteralPath $Reader.OutFile).LastWriteTime).TotalSeconds
        if ($age -gt $MaxAgeSeconds) { return $null }
        # Into a variable first: Windows PowerShell 5.1 passes a JSON array on
        # as one object, and @() around the pipeline would nest it.
        # Shared for writing and deleting, so the reader replacing the file
        # never fails because of this read (review, 2026-11-30).
        $stream = New-Object System.IO.FileStream($Reader.OutFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, ([System.IO.FileShare]'ReadWrite, Delete'))
        try { $text = (New-Object System.IO.StreamReader($stream)).ReadToEnd() } finally { $stream.Dispose() }
        $parsed = $text | ConvertFrom-Json
        return @($parsed)
    } catch { return $null }
}

function Get-PCDoctorLhmReaderProblem {
    # Why the reader gave nothing: the error it wrote, or that it ended.
    param($Reader)
    if (-not $Reader) { return 'it could not be started' }
    $errorFile = $Reader.OutFile + '.error'
    if (Test-Path -LiteralPath $errorFile) {
        try { return (Protect-PCDoctorText -Text ([System.IO.File]::ReadAllText($errorFile)) -MaxLength 400) } catch { }
    }
    if ($Reader.Process -and $Reader.Process.HasExited) { return "it ended with exit code $($Reader.Process.ExitCode)" }
    return 'it wrote nothing in time'
}

function Stop-PCDoctorLhmReader {
    param($Reader)
    if (-not $Reader) { return }
    try { [System.IO.File]::WriteAllText($Reader.StopFile, 'stop') } catch { }
    if ($Reader.Process) {
        try { if (-not $Reader.Process.WaitForExit(10000)) { $Reader.Process.Kill(); $null = $Reader.Process.WaitForExit(5000) } } catch { }
    }
    Remove-Item -LiteralPath $Reader.Dir -Recurse -Force -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------- PresentMon

function Test-PCDoctorSignedBy {
    # True when the file carries a valid Authenticode signature (embedded or
    # through a Windows catalog) whose certificate names the publisher as its
    # CN or O. Used before running any program as administrator.
    param([string]$Path, [string]$Publisher)
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    } catch {
        return $false
    }
    if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate) { return $false }
    # The parsed CN and O fields, compared exactly and with case: a pattern
    # over the whole subject also matched inside another field, such as
    # O="Foo, CN=Intel Corporation" (review 2026-12-15).
    foreach ($field in @(ConvertFrom-PCDoctorDistinguishedName -Name ([string]$signature.SignerCertificate.Subject))) {
        if (($field.Key -ceq 'CN' -or $field.Key -ceq 'O') -and $field.Value -ceq $Publisher) { return $true }
    }
    return $false
}

function ConvertFrom-PCDoctorDistinguishedName {
    # A certificate subject as Windows writes it ('CN=Intel Corporation,
    # O=Intel Corporation, L=Santa Clara, S=CA, C=US') split into its fields,
    # each with Key and Value. A value in double quotes may hold commas, plus
    # signs and equals signs; "" inside it is one quote. A backslash keeps
    # the next character as it is. Keys are upper-cased, values kept as they
    # are, without the quotes.
    param([string]$Name)
    $fields = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrEmpty($Name)) { return }
    $key = New-Object System.Text.StringBuilder
    $value = New-Object System.Text.StringBuilder
    $inKey = $true
    $inQuotes = $false
    $i = 0
    while ($i -le $Name.Length) {
        $atEnd = ($i -eq $Name.Length)
        $c = [char]0
        if (-not $atEnd) { $c = $Name[$i] }
        if (-not $atEnd -and $inQuotes) {
            if ($c -eq '"') {
                if ($i + 1 -lt $Name.Length -and $Name[$i + 1] -eq '"') { [void]$value.Append('"'); $i += 2; continue }
                $inQuotes = $false
            } else {
                [void]$value.Append($c)
            }
        } elseif (-not $atEnd -and $c -eq '\' -and $i + 1 -lt $Name.Length) {
            if ($inKey) { [void]$key.Append($Name[$i + 1]) } else { [void]$value.Append($Name[$i + 1]) }
            $i += 2
            continue
        } elseif ($atEnd -or $c -eq ',' -or $c -eq '+' -or $c -eq ';') {
            $k = $key.ToString().Trim()
            if ($k) { $fields.Add([pscustomobject]@{ Key = $k.ToUpperInvariant(); Value = $value.ToString().Trim() }) }
            [void]$key.Clear()
            [void]$value.Clear()
            $inKey = $true
        } elseif ($inKey -and $c -eq '=') {
            $inKey = $false
        } elseif ($inKey) {
            [void]$key.Append($c)
        } elseif ($c -eq '"' -and $value.ToString().Trim().Length -eq 0) {
            [void]$value.Clear()
            $inQuotes = $true
        } else {
            [void]$value.Append($c)
        }
        $i++
    }
    return $fields.ToArray()
}

function Find-PCDoctorPresentMon {
    # Where is PresentMon? An explicit path, then the collector's own tools
    # folder (Get-Tools.ps1 puts it there), then the PATH - but the PATH only
    # when not elevated, because a folder on the PATH may be writable by
    # anyone. Never downloads. Whatever is found must be signed by Intel,
    # checked again here: Get-Tools.ps1 checked the download, but the tools
    # folder could have been changed since (it travels on a USB stick).
    # Returns @{ Path = <path or $null>; Problem = <text or $null> }.
    param(
        [string]$ExplicitPath,
        [string]$ToolsDir,
        [switch]$Elevated,
        [scriptblock]$IsTrusted = { param($file) Test-PCDoctorSignedBy -Path $file -Publisher 'Intel Corporation' }
    )
    $candidates = @()
    if ($ExplicitPath) {
        if (Test-Path -LiteralPath $ExplicitPath -PathType Leaf) { $candidates += (Resolve-Path -LiteralPath $ExplicitPath).Path }
    } else {
        if ($ToolsDir -and (Test-Path -LiteralPath $ToolsDir)) {
            $candidates += @(Get-ChildItem -LiteralPath $ToolsDir -Filter 'PresentMon*.exe' -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending | ForEach-Object { $_.FullName })
        }
        if (-not $Elevated) {
            foreach ($name in @('PresentMon.exe', 'PresentMon-x64.exe')) {
                $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($command) { $candidates += $command.Source }
            }
        }
    }
    if ($candidates.Count -eq 0) { return @{ Path = $null; Problem = $null } }
    foreach ($candidate in $candidates) {
        if (& $IsTrusted $candidate) { return @{ Path = $candidate; Problem = $null } }
    }
    return @{
        Path    = $null
        Problem = 'A PresentMon program was found but it does not carry a valid Intel signature, so it was not run. Delete the tools folder and run Get-Tools.ps1 again.'
    }
}

function Get-PCDoctorPresentMonArguments {
    # Flags were run for real against PresentMon 2.6.0 (docs/verified-facts.md).
    param([string]$OutputFile, [int]$Seconds, [string]$Process)
    $arguments = @(
        '--output_file', ('"{0}"' -f $OutputFile),
        '--timed', [string]$Seconds,
        '--terminate_after_timed',
        '--no_console_stats',
        '--stop_existing_session',
        '--session_name', 'PCDoctor'
    )
    if ($Process) { $arguments += @('--process_name', ('"{0}"' -f $Process)) }
    return , $arguments
}

function Select-PCDoctorPresentMonRows {
    # PresentMon records every program that draws to the screen. Keep only the
    # frame rows of the one being tested - the named process, or the busiest
    # one that is not part of the Windows shell. The other programs' rows are
    # deleted; from 1.0.1 their names, frame counts and GPU time are kept in
    # other_programs (docs/privacy.md). Returns what was kept, and picked_by:
    # 'named', 'gpu_time' or 'frames'.
    # "Busiest" is the most GPU time (the sum of MsGPUBusy, or GPUBusy /
    # msGPUActive in other layouts), not the most frames: a game capped at
    # 165 FPS draws fewer frames than a browser redrawing at a 360 Hz
    # refresh rate, and on 2026-12-02 the browser was kept and the game's
    # frames were removed. The frame count decides only when no GPU time was
    # recorded.
    param([string]$Path, [string]$Destination, [string]$Process)
    # process_ids: the kept rows' ProcessID values, used only in memory to
    # tell when the game was the window in front (never written out).
    # other_programs: one entry per removed program - its name (the program
    # file, e.g. chrome.exe, passed through Protect-PCDoctorText), frame count
    # and GPU time - so a wrong pick shows at once (docs/privacy.md). The
    # removed programs' frame rows are still deleted.
    $result = [ordered]@{ application = $null; frames = 0; other_processes_removed = 0; process_ids = @()
        gpu_busy_seconds = $null; other_programs = @(); most_frames_elsewhere = 0; most_frames_elsewhere_name = $null
        picked_by = $null; unknown_layout = $false }
    if (-not (Test-Path -LiteralPath $Path)) { return $result }

    $counts = @{}
    $gpuMs = @{}
    $reader = New-Object System.IO.StreamReader($Path)
    try {
        $header = $reader.ReadLine()
        if ($null -eq $header) { return $result }
        $columns = @($header.Split(','))
        $appIndex = -1
        $pidIndex = -1
        $gpuIndex = -1
        for ($i = 0; $i -lt $columns.Count; $i++) {
            $name = $columns[$i].Trim().Trim([char]0xFEFF)
            if ($appIndex -lt 0 -and $name -ieq 'Application') { $appIndex = $i }
            if ($pidIndex -lt 0 -and $name -ieq 'ProcessID') { $pidIndex = $i }
            if ($gpuIndex -lt 0 -and @('MsGPUBusy', 'GPUBusy', 'msGPUActive') -icontains $name) { $gpuIndex = $i }
        }
        if ($appIndex -lt 0) {
            # Not a layout we know. The file would hold every program's rows
            # with no way to keep only the game's, so it is not kept at all
            # (security audit, 2026-12-10; it used to be copied whole).
            $result.unknown_layout = $true
            return $result
        }
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Length -eq 0) { continue }
            # A cut-off last line (PresentMon stopped) has no application
            # column: skip it rather than count it for the previous one.
            $cells = $line.Split(',', $appIndex + 2)
            if ($cells.Count -le $appIndex) { continue }
            $app = $cells[$appIndex].Trim()
            if ($counts.ContainsKey($app)) { $counts[$app]++ } else { $counts[$app] = 1; $gpuMs[$app] = 0.0 }
            if ($gpuIndex -ge 0) {
                $cells = $line.Split(',', $gpuIndex + 2)
                $ms = 0.0
                if ($cells.Count -gt $gpuIndex -and
                    [double]::TryParse($cells[$gpuIndex].Trim(), [Globalization.NumberStyles]::Float,
                        [Globalization.CultureInfo]::InvariantCulture, [ref]$ms) -and
                    $ms -gt 0 -and $ms -lt 10000) {
                    $gpuMs[$app] += $ms
                }
            }
        }
    } finally { $reader.Close() }
    if ($counts.Count -eq 0) { return $result }

    $chosen = $null
    if ($Process) {
        $wanted = $Process.Trim()
        foreach ($app in $counts.Keys) {
            if ($app -ieq $wanted -or $app -ieq ($wanted + '.exe')) { $chosen = $app; $result.picked_by = 'named'; break }
        }
    }
    if (-not $chosen) {
        $pool = @($counts.Keys | Where-Object { -not (Test-PCDoctorNeverTheGame -Name $_) })
        if ($pool.Count -eq 0) { $pool = @($counts.Keys) }
        $byGpu = @($pool | Where-Object { $gpuMs[$_] -gt 0 })
        if ($byGpu.Count -gt 0) {
            $chosen = $byGpu | Sort-Object { $gpuMs[$_] } -Descending | Select-Object -First 1
            $result.picked_by = 'gpu_time'
        } else {
            $chosen = $pool | Sort-Object { $counts[$_] } -Descending | Select-Object -First 1
            $result.picked_by = 'frames'
        }
    }

    $reader = New-Object System.IO.StreamReader($Path)
    $writer = New-Object System.IO.StreamWriter($Destination, $false, (New-Object System.Text.UTF8Encoding($false)))
    $processIds = @{}
    try {
        $writer.WriteLine($reader.ReadLine())
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Length -eq 0) { continue }
            # A cut-off last line (PresentMon stopped) has no application
            # column: skip it rather than count it for the previous one.
            $cells = $line.Split(',', $appIndex + 2)
            if ($cells.Count -le $appIndex) { continue }
            $app = $cells[$appIndex].Trim()
            if ($app -eq $chosen) {
                $writer.WriteLine($line)
                if ($pidIndex -ge 0) {
                    $cells = $line.Split(',', $pidIndex + 2)
                    $id = 0L
                    if ($cells.Count -gt $pidIndex -and [long]::TryParse($cells[$pidIndex].Trim(), [ref]$id) -and $id -gt 0) { $processIds[$id] = $true }
                }
            }
        }
    } finally {
        $writer.Close()
        $reader.Close()
    }
    $result.application = $chosen
    $result.frames = $counts[$chosen]
    $result.other_processes_removed = $counts.Count - 1
    $result.process_ids = @($processIds.Keys | Sort-Object)
    if ($gpuMs[$chosen] -gt 0) { $result.gpu_busy_seconds = [math]::Round($gpuMs[$chosen] / 1000.0, 1) }
    $others = @($counts.Keys | Where-Object { $_ -ne $chosen } |
        Sort-Object @{ Expression = { $gpuMs[$_] }; Descending = $true }, @{ Expression = { $counts[$_] }; Descending = $true } |
        Select-Object -First 20)
    $result.other_programs = @($others | ForEach-Object {
        [ordered]@{
            name             = (Protect-PCDoctorText -Text $_ -MaxLength 64)
            frames           = $counts[$_]
            gpu_busy_seconds = $(if ($gpuMs[$_] -gt 0) { [math]::Round($gpuMs[$_] / 1000.0, 1) } else { $null })
        }
    })
    # The program with the most frames among those that could have been
    # picked: every other program, not only the 20 listed, and never the
    # Windows shell (dwm.exe at a high refresh rate is not a candidate).
    foreach ($app in $counts.Keys) {
        if ($app -eq $chosen -or (Test-PCDoctorNeverTheGame -Name $app)) { continue }
        if ($counts[$app] -gt $result.most_frames_elsewhere) {
            $result.most_frames_elsewhere = $counts[$app]
            $result.most_frames_elsewhere_name = Protect-PCDoctorText -Text $app -MaxLength 64
        }
    }
    return $result
}

# ----------------------------------------------------------------- upload

function Enable-PCDoctorModernTls {
    # HttpClient on .NET Framework (Windows PowerShell 5.1) offers only the
    # protocols in ServicePointManager.SecurityProtocol, which is SSL 3 and
    # TLS 1.0 there unless the PC has the SchUseStrongCrypto setting, so an
    # upload to an https dashboard could fail (review 2026-12-15). TLS 1.2 is
    # added, and TLS 1.3 where this .NET knows it (checked by name, so an
    # older .NET does not fail on it) and Windows has it (build 20348 and
    # later: Windows 11, Server 2022; asking an older Windows for it can make
    # the connection fail). A value of SystemDefault (0) is left alone:
    # Windows then picks, and adding protocols to it would turn its choice
    # off. PowerShell 7's HttpClient does not read this setting.
    param([int]$WindowsBuild = [Environment]::OSVersion.Version.Build)
    try {
        $current = [Net.ServicePointManager]::SecurityProtocol
        if ([int]$current -eq 0) { return }
        $wanted = $current -bor [Net.SecurityProtocolType]::Tls12
        if ($WindowsBuild -ge 20348 -and [enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') {
            $wanted = $wanted -bor [Net.SecurityProtocolType]'Tls13'
        }
        [Net.ServicePointManager]::SecurityProtocol = $wanted
    } catch { }
}

function Send-PCDoctorRun {
    # POST the zip to a PC Doctor server. Returns the server's answer, or
    # throws with a message worth showing.
    param([string]$ZipPath, [string]$Url, [string]$Label)
    Enable-PCDoctorModernTls
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(120)
    $stream = [System.IO.File]::OpenRead($ZipPath)
    try {
        $form = New-Object System.Net.Http.MultipartFormDataContent
        $file = New-Object System.Net.Http.StreamContent($stream)
        $file.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/zip')
        $form.Add($file, 'file', [System.IO.Path]::GetFileName($ZipPath))
        if ($Label) { $form.Add((New-Object System.Net.Http.StringContent($Label)), 'label') }
        $response = $client.PostAsync(($Url.TrimEnd('/') + '/api/runs'), $form).GetAwaiter().GetResult()
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) {
            throw "The server answered $([int]$response.StatusCode): $body"
        }
        return ($body | ConvertFrom-Json)
    } finally {
        $stream.Dispose()
        $client.Dispose()
    }
}

function Get-PCDoctorResultLink {
    # The address of the diagnosis after an upload, built only from parts that
    # have the expected shape: an http(s) server, a private key of URL-safe
    # characters or a 32-character run id. Anything else from the server gives
    # no link at all, so a hostile answer cannot make the collector open some
    # other address.
    param([string]$BaseUrl, $Answer)
    $base = $BaseUrl.TrimEnd('/')
    # \z, not $: .NET's $ also matches before a final newline (review 2026-12-14).
    if ($base -notmatch '^https?://[^\s/?#]+\z') { return $null }
    $key = [string]$Answer.share_key
    if ($key) {
        if ($key -cmatch '^[A-Za-z0-9_-]{16,128}\z') { return "$base/r/$key" }
        return $null
    }
    $id = [string]$Answer.run.id
    if ($id -cmatch '^[0-9a-f]{32}\z') { return "$base/runs/$id" }
    return $null
}

function Get-PCDoctorSendTo {
    # The PC Doctor server this copy was downloaded from: send-to.txt next to
    # the script, one http(s) address with no path. A dashboard adds it to the
    # zip it hands out. Anything else, or no file: $null.
    param([string]$Folder)
    $file = Join-Path $Folder 'send-to.txt'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    try { $lines = @(Get-Content -LiteralPath $file -TotalCount 5 -ErrorAction Stop) } catch { return $null }
    $url = (@($lines | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ }) | Select-Object -First 1)
    if (-not $url -or $url.Length -gt 200) { return $null }
    $url = $url.TrimEnd('/')
    # Case-sensitive: with case folding .NET lets look-alikes such as the
    # Kelvin sign (U+212A) match [A-Za-z] (review 2026-12-14).
    if ($url -cnotmatch '^https?://[A-Za-z0-9.:\[\]-]+\z') { return $null }
    return $url
}

function Test-PCDoctorResultLinkFile {
    # The only file the administrator window may write the result link to:
    # pcdoctor-link-<32 hex>.txt directly in this user's temp folder, as
    # PCDoctor.cmd names it. Anything else is refused, so the argument cannot
    # make an administrator process write somewhere else.
    param([string]$Path)
    if (-not $Path) { return $false }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\', '/')
        $folder = [System.IO.Path]::GetDirectoryName($full).TrimEnd('\', '/')
    } catch { return $false }
    if (-not [string]::Equals($folder, $temp, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    return ([System.IO.Path]::GetFileName($full) -cmatch '^pcdoctor-link-[0-9a-f]{32}\.txt\z')
}

function Write-PCDoctorResultLink {
    # Hand the result link to the window that started this one. Written to a
    # side file first and then renamed, so the reader never sees half a line.
    param([string]$Path, [string]$Link)
    if (-not (Test-PCDoctorResultLinkFile -Path $Path)) { return $false }
    if (-not (Read-PCDoctorHandedLink -Text $Link)) { return $false }
    $partial = "$Path.partial"
    # This runs as administrator in a folder the user owns: never follow a
    # link planted there (review 2026-12-14). The temp folder must not be a
    # junction or link, and the side file must not exist in any form: it is
    # created new, so an existing file or link makes the open fail.
    try {
        $folder = Get-Item -LiteralPath ([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Path))) -Force -ErrorAction Stop
        if ($folder.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        if (Get-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue) { return $false }
    } catch { return $false }
    try {
        $stream = [System.IO.File]::Open($partial, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($Link)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        Move-Item -LiteralPath $partial -Destination $Path -Force -ErrorAction Stop
        return $true
    } catch {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        return $false
    }
}

function Read-PCDoctorHandedLink {
    # A result link as Get-PCDoctorResultLink builds it, or $null: from a file
    # (-Path) or text (-Text). Only such a link is ever opened in a browser.
    param([string]$Path, [string]$Text)
    if ($Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
        try { $Text = [string](Get-Content -LiteralPath $Path -Raw -ErrorAction Stop) } catch { return $null }
    }
    if (-not $Text) { return $null }
    $Text = $Text.Trim()
    if ($Text -cmatch '^https?://[A-Za-z0-9.:\[\]-]+/(r/[A-Za-z0-9_-]{16,128}|runs/[0-9a-f]{32})\z') { return $Text }
    return $null
}

function Start-PCDoctorElevated {
    # PCDoctor.cmd, not elevated: run it again as administrator and wait. The
    # administrator window writes the result link to a file in this user's
    # temp folder; this side opens it, so the browser never runs as
    # administrator. 0 = it ran; 1 = Windows refused or the user said no.
    param([string]$Self, [string]$Arguments, [int]$PollMilliseconds = 500)
    # Started by a program (the PC Doctor window's "Check this PC"), not a
    # person: nothing to open here, so do not wait. PowerShell also takes the
    # switch shortened, down to -Non (the other -No... switches differ there).
    if (([string]$Arguments) -match '(^|\s)-non(i(n(t(e(r(a(c(t(i(v(e)?)?)?)?)?)?)?)?)?)?)?(:\$true)?(\s|$)') {
        try {
            Start-Process -FilePath $Self -Verb RunAs -ArgumentList $Arguments -ErrorAction Stop
            return 0
        } catch { return 1 }
    }
    $file = Join-Path ([System.IO.Path]::GetTempPath()) ('pcdoctor-link-' + [guid]::NewGuid().ToString('N') + '.txt')
    $all = (@(([string]$Arguments).Trim(), ('-ResultLinkFile "{0}"' -f $file)) | Where-Object { $_ }) -join ' '
    try {
        $process = Start-Process -FilePath $Self -Verb RunAs -ArgumentList $all -PassThru -ErrorAction Stop
    } catch { return 1 }
    Write-Host ''
    Write-Host 'The check runs in the administrator window. Leave this one open: it opens the'
    Write-Host 'diagnosis in your browser when it is ready, and closes with the other window.'
    try {
        while ($true) {
            $link = Read-PCDoctorHandedLink -Path $file
            if ($link) {
                # ?sent=1 tells the page this browser's PC sent the check, so a
                # later check can be compared with it (only a private link takes it).
                Start-Process $(if ($link -cmatch '/r/') { $link + '?sent=1' } else { $link })
                Write-Host "Opened the diagnosis: $link"
                break
            }
            if (-not $process -or $process.HasExited) { break }
            Start-Sleep -Milliseconds $PollMilliseconds
        }
    } finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
    return 0
}

# ---------------------------------------------------------------- monitor
# The live monitor (Watch-PCDoctor.ps1, "Monitor this PC" in the portable PC
# Doctor window): the same sensor readings as a capture, once a second, sent
# to this PC's own dashboard as live samples, plus a CPU load test. Nothing
# here reads anything a capture does not; only sensor numbers and the names of
# the parts they belong to leave the PC.

function Test-PCDoctorLiveUrl {
    # The only address the monitor sends samples to: a PC Doctor server's
    # live samples path, http(s), no user name or password, no query. Plain
    # http only to this PC or a private network address; anything further
    # needs https. Case-sensitive, so look-alike letters do not pass.
    param([string]$Url)
    if (-not $Url -or $Url.Length -gt 300) { return $false }
    $match = [regex]::Match($Url, '^(?<scheme>https?)://(?<host>\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+)(?::(?<port>\d{1,5}))?/api/live/[A-Za-z0-9_-]{16,128}/samples\z')
    if (-not $match.Success) { return $false }
    if ($match.Groups['port'].Success -and ([int]$match.Groups['port'].Value -lt 1 -or [int]$match.Groups['port'].Value -gt 65535)) { return $false }
    if ($match.Groups['scheme'].Value -eq 'https') { return $true }
    $name = $match.Groups['host'].Value.Trim('[', ']').ToLowerInvariant()
    if ($name -eq 'localhost') { return $true }
    $address = $null
    if (-not [System.Net.IPAddress]::TryParse($name, [ref]$address)) { return $false }
    if ([System.Net.IPAddress]::IsLoopback($address)) { return $true }
    if ($address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        return ($address.IsIPv6LinkLocal -or $address.IsIPv6SiteLocal -or ($address.GetAddressBytes()[0] -band 0xFE) -eq 0xFC)
    }
    $bytes = $address.GetAddressBytes()
    return ($bytes[0] -eq 10 -or ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168) -or ($bytes[0] -eq 169 -and $bytes[1] -eq 254))
}

function ConvertTo-PCDoctorLiveNumber {
    # A finite number rounded to $Digits decimals, or $null.
    param($Value, [int]$Digits = 2)
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    try { $number = [double]$Value } catch { return $null }
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or [math]::Abs($number) -gt 1e6) { return $null }
    return [math]::Round($number, $Digits)
}

function ConvertTo-PCDoctorLiveSensorLine {
    # One live "sensor" line (NDJSON, api/pcdoctor_api/services/live.py):
    # {"type":"sensor","t":<seconds>,"values":{<column>: number}}. The
    # columns are the sensors.csv columns, in their order, then $Extra (the
    # load test's own figures). Empty readings are left out. $null when no
    # column has a reading.
    param([double]$Seconds, [hashtable]$Sample, $Extra)
    $values = [ordered]@{}
    foreach ($column in $script:SensorColumns) {
        if ($Sample -and $Sample.ContainsKey($column)) {
            $number = ConvertTo-PCDoctorLiveNumber $Sample[$column]
            if ($null -ne $number) { $values[$column] = $number }
        }
    }
    if ($Extra) {
        foreach ($name in @($Extra.Keys)) {
            if ([string]$name -cnotmatch '^[a-z][a-z0-9_]{0,39}\z') { continue }
            $number = ConvertTo-PCDoctorLiveNumber $Extra[$name]
            if ($null -ne $number) { $values[[string]$name] = $number }
        }
    }
    if ($values.Count -eq 0) { return $null }
    $time = ConvertTo-PCDoctorLiveNumber ([math]::Max(0.0, $Seconds))
    return (ConvertTo-Json -InputObject ([ordered]@{ type = 'sensor'; t = $time; values = $values }) -Compress -Depth 4)
}

# Units of LibreHardwareMonitor's sensor types, as the live sensor list shows
# them. Throughput comes in bytes per second and is sent in MB/s. A type not
# listed here is left out of the list.
$script:SensorUnits = [ordered]@{
    Temperature = 'C'; Load = '%'; Clock = 'MHz'; Power = 'W'; Voltage = 'V'; Current = 'A'
    Fan = 'RPM'; Control = '%'; Data = 'GB'; SmallData = 'MB'; Throughput = 'MB/s'; Level = '%'
    Factor = 'x'; Frequency = 'Hz'; Energy = 'mWh'; Noise = 'dBA'
}
$script:HardwareKinds = @('Cpu', 'GpuNvidia', 'GpuAmd', 'GpuIntel', 'Memory', 'Motherboard', 'SuperIO', 'Storage', 'Network', 'Battery')
$script:HardwareGenericNames = @{
    Cpu = 'CPU'; GpuNvidia = 'NVIDIA graphics card'; GpuAmd = 'AMD graphics card'; GpuIntel = 'Intel graphics'
    Memory = 'Memory'; Motherboard = 'Motherboard'; SuperIO = 'Motherboard sensors'; Storage = 'Drive'
    Network = 'Network adapter'; Battery = 'Battery'; Other = 'Other'
}

function Get-PCDoctorSensorUnit {
    # The unit shown for a LibreHardwareMonitor sensor type, or $null.
    param([string]$Type)
    if ($Type -and $script:SensorUnits.Contains($Type)) { return $script:SensorUnits[$Type] }
    return $null
}

function Get-PCDoctorHardwareKind {
    # The live list's kind of a part: LibreHardwareMonitorLib's HardwareType
    # when the reader gave one, else guessed from the sensor id's first part
    # (/amdcpu/0/..., /gpu-nvidia/0/..., /nvme/1/...). Anything else: Other.
    param([string]$Kind, [string]$SensorId)
    foreach ($known in $script:HardwareKinds) { if ($Kind -eq $known) { return $known } }
    if ($SensorId -match '^/([a-z0-9-]+)/') {
        switch ($Matches[1]) {
            { $_ -in @('intelcpu', 'amdcpu', 'genericcpu') } { return 'Cpu' }
            'gpu-nvidia' { return 'GpuNvidia' }
            'gpu-amd' { return 'GpuAmd' }
            'gpu-intel' { return 'GpuIntel' }
            { $_ -in @('ram', 'memory', 'vram') } { return 'Memory' }
            { $_ -in @('motherboard', 'mainboard') } { return 'Motherboard' }
            'lpc' { return 'SuperIO' }
            { $_ -in @('hdd', 'ssd', 'nvme', 'storage', 'ata') } { return 'Storage' }
            { $_ -in @('nic', 'network') } { return 'Network' }
            'battery' { return 'Battery' }
        }
    }
    return 'Other'
}

function ConvertTo-PCDoctorSensorTree {
    # Every sensor, grouped by the part it belongs to, for the live sensor
    # list (like HWiNFO's): a list of @{ name; kind; sensors = @(@{ name;
    # type; value; unit }) }. Readings without a number and types without a
    # unit are left out; at most $MaxSensors sensors in all. Names are cut to
    # 80 characters and scrubbed like event text (a drive's or a network
    # adapter's name can hold more than a model). A part's name is the one
    # the reader gave (Hardware); without one (LibreHardwareMonitor's web
    # server) a plain name for its kind. A name already taken is numbered.
    param([object[]]$Sensors, [int]$MaxSensors = 600)
    $groups = New-Object System.Collections.Generic.List[object]
    $byKey = @{}
    $usedNames = @{}
    $total = 0
    foreach ($sensor in @($Sensors)) {
        if ($null -eq $sensor -or $total -ge $MaxSensors) { continue }
        $unit = Get-PCDoctorSensorUnit ([string]$sensor.Type)
        if (-not $unit) { continue }
        $value = $sensor.Value
        if ($sensor.Type -eq 'Throughput' -and $null -ne $value) {
            try { $value = [double]$value / 1MB } catch { $value = $null }
        }
        $value = ConvertTo-PCDoctorLiveNumber $value
        if ($null -eq $value) { continue }
        $id = [string]$sensor.SensorId
        $hardware = ''
        try { $hardware = [string]$sensor.Hardware } catch { }
        $kindText = ''
        try { $kindText = [string]$sensor.Kind } catch { }
        $kind = Get-PCDoctorHardwareKind -Kind $kindText -SensorId $id
        # The part: the sensor id without its last two parts (type, index).
        $part = $id
        if ($id -match '^(.+)/[^/]+/\d+$') { $part = $Matches[1] }
        $key = $kind + '|' + $part + '|' + $hardware
        if (-not $byKey.ContainsKey($key)) {
            $name = Protect-PCDoctorText -Text $hardware -MaxLength 80
            if (-not $name) { $name = $script:HardwareGenericNames[$kind] }
            # Every part gets its own name: the dashboard keeps each sensor's
            # lowest, highest and average under the part's and the sensor's
            # names, so two identical drives (or two unnamed ones) would share
            # one set of figures. The second is "<name> 2", still at most 80
            # characters.
            $base = $name
            $number = 2
            while ($usedNames.ContainsKey($name)) {
                $suffix = ' ' + $number
                $name = $base.Substring(0, [math]::Min($base.Length, 80 - $suffix.Length)).TrimEnd() + $suffix
                $number++
            }
            $usedNames[$name] = $true
            $group = [ordered]@{ name = $name; kind = $kind; sensors = (New-Object System.Collections.Generic.List[object]) }
            $byKey[$key] = $group
            $groups.Add($group)
        }
        $sensorName = Protect-PCDoctorText -Text ([string]$sensor.Text) -MaxLength 80
        if (-not $sensorName) { $sensorName = [string]$sensor.Type }
        $byKey[$key].sensors.Add([ordered]@{ name = $sensorName; type = [string]$sensor.Type; value = $value; unit = $unit })
        $total++
    }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($group in $groups) {
        $out.Add([ordered]@{ name = $group.name; kind = $group.kind; sensors = $group.sensors.ToArray() })
    }
    return , $out.ToArray()
}

function ConvertTo-PCDoctorLiveTreeLine {
    # One live "tree" line: {"type":"tree","t":<seconds>,"hardware":[...]}
    # from ConvertTo-PCDoctorSensorTree. $null when there is nothing in it.
    param([double]$Seconds, [object[]]$Hardware)
    if (-not $Hardware -or @($Hardware).Count -eq 0) { return $null }
    $time = ConvertTo-PCDoctorLiveNumber ([math]::Max(0.0, $Seconds))
    return (ConvertTo-Json -InputObject ([ordered]@{ type = 'tree'; t = $time; hardware = @($Hardware) }) -Compress -Depth 6)
}

function Get-PCDoctorLhmHardwareSensors {
    # LibreHardwareMonitor's web server, like Get-PCDoctorLhmSensors, but
    # each sensor also carries the name of the part it belongs to (Hardware),
    # from the nodes that have a HardwareId (newer versions). The computer's
    # own node (named after the PC) is never used as a name. $null when it is
    # not running.
    param([string]$Url = 'http://localhost:8085', [int]$TimeoutSec = 2)
    try {
        $tree = Invoke-RestMethod -Uri ($Url.TrimEnd('/') + '/data.json') -TimeoutSec $TimeoutSec -ErrorAction Stop
    } catch { return $null }
    $names = @{}
    $stack = New-Object System.Collections.Stack
    $stack.Push($tree)
    while ($stack.Count -gt 0) {
        $node = $stack.Pop()
        if ($null -eq $node) { continue }
        $hardwareId = $null
        try { $hardwareId = [string]$node.HardwareId } catch { }
        if ($hardwareId) { try { $names[$hardwareId] = [string]$node.Text } catch { } }
        $children = $null
        try { $children = $node.Children } catch { }
        foreach ($child in @($children)) { if ($null -ne $child) { $stack.Push($child) } }
    }
    $sensors = ConvertFrom-PCDoctorLhmTree $tree
    if ($sensors.Count -eq 0) { return $null }
    foreach ($sensor in $sensors) {
        $best = ''
        foreach ($id in $names.Keys) {
            if ($sensor.SensorId.StartsWith($id + '/') -and $id.Length -gt $best.Length) { $best = $id }
        }
        $sensor | Add-Member -NotePropertyName Hardware -NotePropertyValue $(if ($best) { $names[$best] } else { '' })
    }
    return $sensors
}

function Get-PCDoctorSamplePeak {
    # The highest reading of one column over a list of samples, or $null.
    param([object[]]$Samples, [string]$Column)
    $peak = $null
    foreach ($sample in @($Samples)) {
        if ($null -eq $sample -or -not ($sample -is [System.Collections.IDictionary]) -or -not $sample.Contains($Column)) { continue }
        $value = ConvertTo-PCDoctorLiveNumber $sample[$Column]
        if ($null -ne $value -and ($null -eq $peak -or $value -gt $peak)) { $peak = $value }
    }
    return $peak
}

function ConvertTo-PCDoctorStressResult {
    # manifest.json's stress_test (docs/run-format.md) from the load test's
    # counters: work units and errors per thread, how long it ran, when the
    # first error came (-1 or $null: none), the power peaks, and the kernel
    # that ran ($Load: vector, vector4 or scalar; $Lanes: numbers per
    # instruction). load_version is the load test's version: scores of
    # different versions are not comparable.
    param(
        [ValidateSet('cpu', 'power')][string]$Kind = 'cpu',
        [int]$RequestedSeconds,
        [double]$Seconds,
        [long[]]$Units,
        [long[]]$Errors,
        $FirstErrorSeconds,
        [bool]$StoppedEarly,
        $PeakCpuPowerW,
        $PeakGpuPowerW,
        [string]$Load,
        [int]$Lanes
    )
    if ($null -eq $Units) { $Units = [long[]]@() }
    if ($null -eq $Errors) { $Errors = [long[]]@() }
    $time = [math]::Max(0.001, $Seconds)
    $totalUnits = [long]0
    $perThread = New-Object System.Collections.Generic.List[double]
    foreach ($count in $Units) {
        $totalUnits += [long]$count
        $perThread.Add([math]::Round([double]$count / $time, 2))
    }
    $totalErrors = [long]0
    foreach ($count in $Errors) { $totalErrors += [long]$count }
    $first = $null
    if ($null -ne $FirstErrorSeconds -and [double]$FirstErrorSeconds -ge 0 -and $totalErrors -gt 0) { $first = [math]::Round([double]$FirstErrorSeconds, 1) }
    return [ordered]@{
        kind                        = $Kind
        requested_seconds           = $RequestedSeconds
        seconds                     = [math]::Round([math]::Max(0.0, $Seconds), 1)
        stopped_early               = $StoppedEarly
        threads                     = $Units.Count
        work_units                  = $totalUnits
        units_per_second            = [math]::Round([double]$totalUnits / $time, 1)
        units_per_second_per_thread = $perThread.ToArray()
        errors                      = $totalErrors
        errors_per_thread           = [long[]]$Errors
        first_error_seconds         = $first
        check                       = 'Each work unit turns 2048 numbers through a fixed sequence of floating-point (vector where the CPU allows) and integer steps and compares the result bit for bit with the answer worked out once when the test started.'
        load_version                = $script:LoadTestVersion
        load                        = $(if ($Load -in @('vector', 'vector4', 'scalar')) { $Load } else { $null })
        load_lanes                  = $(if ($Lanes -gt 0) { $Lanes } else { $null })
        peak_cpu_power_w            = ConvertTo-PCDoctorLiveNumber $PeakCpuPowerW 1
        peak_gpu_power_w            = ConvertTo-PCDoctorLiveNumber $PeakGpuPowerW 1
    }
}

function ConvertTo-PCDoctorLiveBenchmarkLine {
    # The finished load test as one live "benchmark" line, which the
    # Monitor page lists under "Load test results in this session":
    # {"type":"benchmark","name":"cpu","version":2,"seconds":..,"score":..,
    # "errors":..,"t_start":..,"t_end":..,"completed":true}. The score is
    # work units per second; version is the load test's version (2 from
    # 2026-12-19; the page shows it next to the score, and scores of
    # different versions are not comparable); t_start and t_end are on the
    # live readings' clock. $Result is ConvertTo-PCDoctorStressResult's
    # output.
    param($Result, [double]$StartSeconds, [double]$EndSeconds)
    if (-not $Result) { return $null }
    $line = [ordered]@{
        type      = 'benchmark'
        name      = 'cpu'
        version   = $script:LoadTestVersion
        seconds   = ConvertTo-PCDoctorLiveNumber $Result.seconds 1
        score     = ConvertTo-PCDoctorLiveNumber $Result.units_per_second 1
        errors    = [long]$Result.errors
        t_start   = ConvertTo-PCDoctorLiveNumber ([math]::Max(0.0, $StartSeconds))
        t_end     = ConvertTo-PCDoctorLiveNumber ([math]::Max(0.0, $EndSeconds))
        completed = (-not $Result.stopped_early)
    }
    return (ConvertTo-Json -InputObject $line -Compress)
}

function Format-PCDoctorMonitorLine {
    # One console line with the main readings, e.g.
    # "CPU 71.5 C 98% 4650 MHz 120 W | GPU 62 C 35% 180 W | RAM 41%".
    param([hashtable]$Sample)
    $groups = @(
        @('CPU', @(@('cpu_temp_c', '{0:0.0} C'), @('cpu_load_pct', '{0:0}%'), @('cpu_clock_mhz', '{0:0} MHz'), @('cpu_power_w', '{0:0} W'))),
        @('GPU', @(@('gpu_temp_c', '{0:0} C'), @('gpu_load_pct', '{0:0}%'), @('gpu_power_w', '{0:0} W'))),
        @('RAM', @(, @('ram_used_pct', '{0:0}%')))
    )
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($group in $groups) {
        $cells = New-Object System.Collections.Generic.List[string]
        foreach ($pair in $group[1]) {
            $column = $pair[0]
            if ($Sample -and $Sample.ContainsKey($column) -and $null -ne $Sample[$column]) { $cells.Add(($pair[1] -f [double]$Sample[$column])) }
        }
        if ($cells.Count -gt 0) { $parts.Add($group[0] + ' ' + ($cells -join ' ')) }
        elseif ($group[0] -ne 'RAM') { $parts.Add($group[0] + ' -') }
    }
    return ($parts -join ' | ')
}

# The CPU load test: one thread per logical processor, each running work
# units that turn 2048 numbers through a fixed sequence of floating-point
# and integer steps and compare the result bit for bit with the answer
# worked out once at the start. A stable CPU gets the same answer every
# time; a wrong one is counted as an error (an unstable overclock or
# undervolt, memory, power or heat). Below normal priority, so the monitor
# keeps reading and sending sensors.
#
# Load test version 2 (2026-12-19). Version 1 ran one long chain of square
# roots and divisions, each step waiting for the one before: the CPU spent
# most of its time waiting, and a Ryzen 7 9800X3D drew 84 W and stayed at
# 54 C, so a weak cooler or an unstable undervolt went unseen. Version 2
# keeps every floating-point unit busy: 1024 independent pairs of numbers,
# each turned four times per pass with multiply and add (rotations, which
# keep the numbers in range and never let an error fade out), plus a
# multiply and xor mix of 2048 integers, all within 16 KB per thread so it
# stays in the core's own cache. The kernel is the widest one that runs on
# this PC: Vector<T> (AVX2 on most PCs, 8 numbers per instruction), then
# Vector4 (SSE, 4 numbers), then plain scalar code. Every kernel computes
# exactly the same numbers in the same order, so it is used only when its
# answer equals the scalar kernel's bit for bit. Scores of version 2 are
# not comparable with version 1.
$script:LoadTestVersion = 2
# The kernel Select-PCDoctorLoadKernel chose, once per session.
$script:LoadKernel = $null

$script:LoadTestSource = @'
using System;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading;

public static class PCDoctorLoadTest {
    // Numbers in one work unit's answer (floating-point and integer each).
    public const int Size = 2048;
    static Thread[] threads = new Thread[0];
    // Logical processors per processor group, or null (one group, or not
    // known). Over 64 threads Windows splits them into groups, and a
    // process's threads stay in one group unless told otherwise.
    static int[] groupSizes;

    [StructLayout(LayoutKind.Sequential)]
    struct GroupAffinity {
        public UIntPtr Mask;
        public ushort Group;
        public ushort Reserved0;
        public ushort Reserved1;
        public ushort Reserved2;
    }

    [DllImport("kernel32.dll")]
    static extern ushort GetActiveProcessorGroupCount();

    [DllImport("kernel32.dll")]
    static extern uint GetActiveProcessorCount(ushort group);

    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentThread();

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool SetThreadGroupAffinity(IntPtr thread, ref GroupAffinity affinity, IntPtr previous);

    // The logical processors of each group, or null when there is one group.
    public static int[] GroupSizes() {
        try {
            int groups = GetActiveProcessorGroupCount();
            if (groups <= 1) { return null; }
            int[] sizes = new int[groups];
            for (int g = 0; g < groups; g++) { sizes[g] = (int)GetActiveProcessorCount((ushort)g); }
            return sizes;
        } catch (Exception) { return null; }
    }

    // Every logical processor of the PC. Environment.ProcessorCount on
    // Windows PowerShell 5.1 counts only one group: 64 on a 128-thread PC.
    public static int LogicalProcessorCount() {
        int[] sizes = GroupSizes();
        int total = 0;
        if (sizes != null) { foreach (int size in sizes) { total += size; } }
        return total > Environment.ProcessorCount ? total : Environment.ProcessorCount;
    }

    // The group thread number "index" runs in: the threads fill the groups
    // in order, as many as each has processors.
    public static int GroupFor(int index, int[] sizes) {
        if (sizes == null || sizes.Length == 0) { return 0; }
        int total = 0;
        foreach (int size in sizes) { total += size; }
        if (total <= 0) { return 0; }
        int at = index % total;
        for (int g = 0; g < sizes.Length; g++) {
            if (at < sizes[g]) { return g; }
            at -= sizes[g];
        }
        return 0;
    }

    static void JoinGroup(int index) {
        int[] sizes = groupSizes;
        if (sizes == null || IntPtr.Size != 8) { return; }
        int g = GroupFor(index, sizes);
        int size = sizes[g];
        if (size <= 0) { return; }
        try {
            GroupAffinity affinity = new GroupAffinity();
            affinity.Mask = new UIntPtr(size >= 64 ? ulong.MaxValue : (1UL << size) - 1);
            affinity.Group = (ushort)g;
            SetThreadGroupAffinity(GetCurrentThread(), ref affinity, IntPtr.Zero);
        } catch (Exception) { }
    }
    static long[] units = new long[0];
    static long[] errors = new long[0];
    static volatile bool stopping = true;
    static long firstErrorTicks;
    static int[] expectedFloats = new int[0];
    static uint[] expectedIntegers = new uint[0];
    static Func<object> newState;
    static Action<object, int[], uint[]> unit;
    static string kernelName = "";
    static int kernelLanes;
    static readonly Stopwatch watch = new Stopwatch();

    // The kernel the test runs ("vector", "vector4" or "scalar") and how
    // many numbers one of its instructions works on.
    public static string Kernel { get { return kernelName; } }
    public static int Lanes { get { return kernelLanes; } }

    // A kernel is a class with public static NewState() (its own buffers,
    // one set per thread) and Unit(state, floats, integers), which runs one
    // work unit from the start and writes its answer: Size floating-point
    // results as their bits, and Size integers.
    static Func<object> NewStateOf(Type kernel) {
        return (Func<object>)Delegate.CreateDelegate(typeof(Func<object>), kernel.GetMethod("NewState"));
    }

    static Action<object, int[], uint[]> UnitOf(Type kernel) {
        return (Action<object, int[], uint[]>)Delegate.CreateDelegate(typeof(Action<object, int[], uint[]>), kernel.GetMethod("Unit"));
    }

    static bool Same(int[] floats, uint[] integers, int[] otherFloats, uint[] otherIntegers) {
        for (int i = 0; i < Size; i++) {
            if (floats[i] != otherFloats[i] || integers[i] != otherIntegers[i]) { return false; }
        }
        return true;
    }

    // One work unit of a kernel from fresh buffers.
    public static void RunOnce(Type kernel, int[] floats, uint[] integers) {
        UnitOf(kernel)(NewStateOf(kernel)(), floats, integers);
    }

    // True when two kernels give the same answer, bit for bit.
    public static bool Agree(Type first, Type second) {
        try {
            int[] floats = new int[Size], otherFloats = new int[Size];
            uint[] integers = new uint[Size], otherIntegers = new uint[Size];
            RunOnce(first, floats, integers);
            RunOnce(second, otherFloats, otherIntegers);
            return Same(floats, integers, otherFloats, otherIntegers);
        } catch (Exception) { return false; }
    }

    static void CountError(int index) {
        Interlocked.Increment(ref errors[index]);
        Interlocked.CompareExchange(ref firstErrorTicks, watch.Elapsed.Ticks + 1, 0);
    }

    static void Work(object state) {
        int index = (int)state;
        JoinGroup(index);
        Action<object, int[], uint[]> run = unit;
        object buffers;
        try { buffers = newState(); } catch (Exception) { CountError(index); return; }
        int[] floats = new int[Size];
        uint[] integers = new uint[Size];
        while (!stopping) {
            bool right;
            // A wrong index or a broken number can also show as an
            // exception: an error, not the end of the monitor.
            try {
                run(buffers, floats, integers);
                right = Same(floats, integers, expectedFloats, expectedIntegers);
            } catch (Exception) { right = false; }
            if (!right) { CountError(index); }
            Interlocked.Increment(ref units[index]);
        }
    }

    public static bool Running { get { return !stopping; } }

    public static int Start(int count, Type kernel) {
        if (!stopping) { return threads.Length; }
        if (count < 1) { count = 1; }
        if (count > 1024) { count = 1024; }
        Func<object> make = NewStateOf(kernel);
        Action<object, int[], uint[]> run = UnitOf(kernel);
        int[] floats = new int[Size], againFloats = new int[Size];
        uint[] integers = new uint[Size], againIntegers = new uint[Size];
        run(make(), floats, integers);
        run(make(), againFloats, againIntegers);
        expectedFloats = floats;
        expectedIntegers = integers;
        newState = make;
        unit = run;
        kernelName = (string)kernel.GetProperty("Name").GetValue(null, null);
        kernelLanes = (int)kernel.GetProperty("Lanes").GetValue(null, null);
        units = new long[count];
        errors = new long[count];
        groupSizes = GroupSizes();
        firstErrorTicks = 0;
        watch.Reset();
        watch.Start();
        if (!Same(floats, integers, againFloats, againIntegers)) {
            // The reference itself came out two ways: already an error.
            errors[0] = 1;
            firstErrorTicks = 1;
        }
        stopping = false;
        threads = new Thread[count];
        for (int i = 0; i < count; i++) {
            Thread thread = new Thread(Work);
            thread.IsBackground = true;
            thread.Priority = ThreadPriority.BelowNormal;
            threads[i] = thread;
            thread.Start(i);
        }
        return count;
    }

    public static void Stop() {
        stopping = true;
        foreach (Thread thread in threads) { thread.Join(5000); }
        watch.Stop();
    }

    public static long[] Units() {
        long[] copy = new long[units.Length];
        for (int i = 0; i < copy.Length; i++) { copy[i] = Interlocked.Read(ref units[i]); }
        return copy;
    }

    public static long[] Errors() {
        long[] copy = new long[errors.Length];
        for (int i = 0; i < copy.Length; i++) { copy[i] = Interlocked.Read(ref errors[i]); }
        return copy;
    }

    public static double Seconds { get { return watch.Elapsed.TotalSeconds; } }

    public static double FirstErrorSeconds {
        get {
            long ticks = Interlocked.Read(ref firstErrorTicks);
            return ticks == 0 ? -1.0 : (ticks - 1) / (double)TimeSpan.TicksPerSecond;
        }
    }
}
'@

# What every kernel computes, in the same order. Element i of the floating-
# point half is paired with element i + 1024; each pass turns every pair by
# four fixed angles (x' = x*cos - y*sin, y' = x*sin + y*cos), which keeps
# the numbers between -1 and 1, then mixes the pair's bits into the integer
# pair i, i + 1024: lo' = (lo xor hi xor bits(x)) * K1 + K2 and
# hi' = ((hi xor bits(y)) + lo') * K3 xor K4. Rounding can hide a wrong
# last bit of a floating-point number a few steps later, so its bits go
# into the integers every pass; the integer steps can be undone, so a wrong
# bit there stays wrong to the end of the unit.
$script:LoadKernelCommon = @'
    public const int Size = 2048;
    const int Half = Size / 2;
    const int Passes = 1024;
    const float C1 = 0.99500417f, S1 = 0.09983342f;
    const float C2 = 0.76484219f, S2 = 0.64421769f;
    const float C3 = 0.26749883f, S3 = 0.96355819f;
    const float C4 = -0.97095817f, S4 = 0.23924933f;
    const uint K1 = 0x9E3779B1u, K2 = 0x7F4A7C15u, K3 = 0x85EBCA6Bu, K4 = 0xC2B2AE35u;
    static float StartFloat(int i) { return (float)((i * 7919) % 2003) / 2003f - 0.5f; }
    static uint StartInteger(int i) { return unchecked((uint)i * 2654435761u + 12345u); }
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    static void Mix(uint[] u, int i, uint xBits, uint yBits) {
        unchecked {
            uint lo = ((u[i] ^ u[i + Half] ^ xBits) * K1) + K2;
            u[i + Half] = (((u[i + Half] ^ yBits) + lo) * K3) ^ K4;
            u[i] = lo;
        }
    }
'@

$script:LoadKernelTypes = [ordered]@{
    vector  = 'PCDoctorLoadKernelVector'
    vector4 = 'PCDoctorLoadKernelVector4'
    scalar  = 'PCDoctorLoadKernelScalar'
}

$script:LoadKernelSources = @{
    # Vector<T>: as wide as the CPU and the runtime allow (8 floats with
    # AVX2). Built into PowerShell 7; on Windows PowerShell 5.1 from
    # System.Numerics.Vectors 4.1.x, which the collector carries (from 1.0.10).
    vector  = @'
using System;
using System.Numerics;
using System.Runtime.CompilerServices;

public static class PCDoctorLoadKernelVector {
//COMMON
    sealed class State { public float[] F = new float[Size]; public uint[] U = new uint[Size]; }
    static readonly float[] startF = new float[Size];
    static readonly uint[] startU = new uint[Size];
    static PCDoctorLoadKernelVector() {
        for (int i = 0; i < Size; i++) { startF[i] = StartFloat(i); startU[i] = StartInteger(i); }
    }
    public static string Name { get { return "vector"; } }
    public static int Lanes { get { return Vector<float>.Count; } }
    // Only with real vector instructions (without them Vector<T> is slower
    // than scalar code) and a width that divides the numbers evenly.
    public static bool Usable {
        get { return Vector.IsHardwareAccelerated && Vector<uint>.Count == Vector<float>.Count && Half % Vector<float>.Count == 0; }
    }
    public static object NewState() { return new State(); }

    [MethodImpl(MethodImplOptions.NoInlining)]
    public static void Unit(object state, int[] floats, uint[] integers) {
        State s = (State)state;
        float[] f = s.F;
        uint[] u = s.U;
        Array.Copy(startF, f, Size);
        Array.Copy(startU, u, Size);
        int w = Vector<float>.Count;
        Vector<float> c1 = new Vector<float>(C1), s1 = new Vector<float>(S1);
        Vector<float> c2 = new Vector<float>(C2), s2 = new Vector<float>(S2);
        Vector<float> c3 = new Vector<float>(C3), s3 = new Vector<float>(S3);
        Vector<float> c4 = new Vector<float>(C4), s4 = new Vector<float>(S4);
        Vector<uint> k1 = new Vector<uint>(K1), k2 = new Vector<uint>(K2);
        Vector<uint> k3 = new Vector<uint>(K3), k4 = new Vector<uint>(K4);
        for (int pass = 0; pass < Passes; pass++) {
            for (int i = 0; i < Half; i += w) {
                Vector<float> x = new Vector<float>(f, i);
                Vector<float> y = new Vector<float>(f, i + Half);
                Vector<float> t;
                t = x * c1 - y * s1; y = x * s1 + y * c1; x = t;
                t = x * c2 - y * s2; y = x * s2 + y * c2; x = t;
                t = x * c3 - y * s3; y = x * s3 + y * c3; x = t;
                t = x * c4 - y * s4; y = x * s4 + y * c4; x = t;
                x.CopyTo(f, i);
                y.CopyTo(f, i + Half);
                Vector<uint> lo = new Vector<uint>(u, i);
                Vector<uint> hi = new Vector<uint>(u, i + Half);
                lo = ((lo ^ hi ^ Vector.AsVectorUInt32(x)) * k1) + k2;
                hi = (((hi ^ Vector.AsVectorUInt32(y)) + lo) * k3) ^ k4;
                lo.CopyTo(u, i);
                hi.CopyTo(u, i + Half);
            }
        }
        Buffer.BlockCopy(f, 0, floats, 0, Size * 4);
        Array.Copy(u, integers, Size);
    }
}
'@
    # Vector4: 4 floats per instruction (SSE). In .NET Framework 4.6 and
    # later, so Windows PowerShell 5.1 has it. The integer steps are plain
    # code here.
    vector4 = @'
using System;
using System.Numerics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

public static class PCDoctorLoadKernelVector4 {
//COMMON
    const int Quads = Half / 4;
    // A Vector4's four floats as their bits.
    [StructLayout(LayoutKind.Explicit)]
    struct QuadBits {
        [FieldOffset(0)] public Vector4 V;
        [FieldOffset(0)] public uint A;
        [FieldOffset(4)] public uint B;
        [FieldOffset(8)] public uint C;
        [FieldOffset(12)] public uint D;
    }
    sealed class State { public Vector4[] X = new Vector4[Quads]; public Vector4[] Y = new Vector4[Quads]; public uint[] U = new uint[Size]; }
    static readonly Vector4[] startX = new Vector4[Quads];
    static readonly Vector4[] startY = new Vector4[Quads];
    static readonly uint[] startU = new uint[Size];
    static PCDoctorLoadKernelVector4() {
        for (int j = 0; j < Quads; j++) {
            int i = 4 * j;
            startX[j] = new Vector4(StartFloat(i), StartFloat(i + 1), StartFloat(i + 2), StartFloat(i + 3));
            startY[j] = new Vector4(StartFloat(Half + i), StartFloat(Half + i + 1), StartFloat(Half + i + 2), StartFloat(Half + i + 3));
        }
        for (int i = 0; i < Size; i++) { startU[i] = StartInteger(i); }
    }
    public static string Name { get { return "vector4"; } }
    public static int Lanes { get { return 4; } }
    public static bool Usable { get { return true; } }
    public static object NewState() { return new State(); }

    [MethodImpl(MethodImplOptions.NoInlining)]
    public static void Unit(object state, int[] floats, uint[] integers) {
        State s = (State)state;
        Vector4[] xs = s.X;
        Vector4[] ys = s.Y;
        uint[] u = s.U;
        Array.Copy(startX, xs, Quads);
        Array.Copy(startY, ys, Quads);
        Array.Copy(startU, u, Size);
        Vector4 c1 = new Vector4(C1), s1 = new Vector4(S1);
        Vector4 c2 = new Vector4(C2), s2 = new Vector4(S2);
        Vector4 c3 = new Vector4(C3), s3 = new Vector4(S3);
        Vector4 c4 = new Vector4(C4), s4 = new Vector4(S4);
        QuadBits bx = new QuadBits();
        QuadBits by = new QuadBits();
        for (int pass = 0; pass < Passes; pass++) {
            for (int j = 0; j < Quads; j++) {
                Vector4 x = xs[j];
                Vector4 y = ys[j];
                Vector4 t;
                t = x * c1 - y * s1; y = x * s1 + y * c1; x = t;
                t = x * c2 - y * s2; y = x * s2 + y * c2; x = t;
                t = x * c3 - y * s3; y = x * s3 + y * c3; x = t;
                t = x * c4 - y * s4; y = x * s4 + y * c4; x = t;
                xs[j] = x;
                ys[j] = y;
                bx.V = x;
                by.V = y;
                int i = 4 * j;
                Mix(u, i, bx.A, by.A);
                Mix(u, i + 1, bx.B, by.B);
                Mix(u, i + 2, bx.C, by.C);
                Mix(u, i + 3, bx.D, by.D);
            }
        }
        for (int j = 0; j < Quads; j++) {
            int i = 4 * j;
            bx.V = xs[j];
            by.V = ys[j];
            floats[i] = (int)bx.A; floats[i + 1] = (int)bx.B; floats[i + 2] = (int)bx.C; floats[i + 3] = (int)bx.D;
            floats[Half + i] = (int)by.A; floats[Half + i + 1] = (int)by.B; floats[Half + i + 2] = (int)by.C; floats[Half + i + 3] = (int)by.D;
        }
        Array.Copy(u, integers, Size);
    }
}
'@
    # Plain code, one number per instruction: runs everywhere, and is the
    # answer the vector kernels must match.
    scalar  = @'
using System;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

public static class PCDoctorLoadKernelScalar {
//COMMON
    // A float's bits.
    [StructLayout(LayoutKind.Explicit)]
    struct FloatBits {
        [FieldOffset(0)] public float F;
        [FieldOffset(0)] public uint U;
    }
    sealed class State { public float[] F = new float[Size]; public uint[] U = new uint[Size]; }
    static readonly float[] startF = new float[Size];
    static readonly uint[] startU = new uint[Size];
    static PCDoctorLoadKernelScalar() {
        for (int i = 0; i < Size; i++) { startF[i] = StartFloat(i); startU[i] = StartInteger(i); }
    }
    public static string Name { get { return "scalar"; } }
    public static int Lanes { get { return 1; } }
    public static bool Usable { get { return true; } }
    public static object NewState() { return new State(); }

    [MethodImpl(MethodImplOptions.NoInlining)]
    public static void Unit(object state, int[] floats, uint[] integers) {
        State s = (State)state;
        float[] f = s.F;
        uint[] u = s.U;
        Array.Copy(startF, f, Size);
        Array.Copy(startU, u, Size);
        FloatBits bx = new FloatBits();
        FloatBits by = new FloatBits();
        for (int pass = 0; pass < Passes; pass++) {
            for (int i = 0; i < Half; i++) {
                float x = f[i];
                float y = f[i + Half];
                float t;
                t = x * C1 - y * S1; y = x * S1 + y * C1; x = t;
                t = x * C2 - y * S2; y = x * S2 + y * C2; x = t;
                t = x * C3 - y * S3; y = x * S3 + y * C3; x = t;
                t = x * C4 - y * S4; y = x * S4 + y * C4; x = t;
                f[i] = x;
                f[i + Half] = y;
                bx.F = x;
                by.F = y;
                Mix(u, i, bx.U, by.U);
            }
        }
        Buffer.BlockCopy(f, 0, floats, 0, Size * 4);
        Array.Copy(u, integers, Size);
    }
}
'@
}

# Vector<T> on Windows PowerShell 5.1 comes from System.Numerics.Vectors
# 4.1.x, which .NET Framework does not have (only a facade of 4.0.0.0). The
# collector carries it: tools\lhm\System.Numerics.Vectors.dll, package 4.6.1
# (assembly 4.1.6.0, no dependencies on .NET Framework 4.6.2 and later),
# fetched from nuget.org and checked by SHA-256 with the temperature
# libraries (temperature-tools.json). It is read once, checked against its
# pin, and loaded from those checked bytes, so no file can be swapped between
# the check and the load. $script:LoadToolsDir: the tools folder (a test
# points it elsewhere).
$script:LoadToolsDir = Join-Path $PSScriptRoot 'tools'

# Hands the checked System.Numerics.Vectors to the runtime when the load
# kernel asks for it: an assembly loaded from bytes is not found by name on
# its own. Written in C#, not as a PowerShell handler, because the kernel's
# threads have no PowerShell to run one. Answers only for
# System.Numerics.Vectors 4.1 or later, up to the loaded version, with
# Microsoft's key.
$script:LoadVectorsResolverSource = @'
using System;
using System.Reflection;

public static class PCDoctorVectorsResolver {
    static readonly object gate = new object();
    static Assembly loaded;
    public static string Register(byte[] image) {
        lock (gate) {
            if (loaded == null) {
                loaded = Assembly.Load(image);
                AppDomain.CurrentDomain.AssemblyResolve += Resolve;
            }
            return loaded.FullName;
        }
    }
    static Assembly Resolve(object sender, ResolveEventArgs args) {
        Assembly have = loaded;
        if (have == null || args == null || args.Name == null) { return null; }
        AssemblyName wanted;
        try { wanted = new AssemblyName(args.Name); } catch (Exception) { return null; }
        AssemblyName own = have.GetName();
        if (!string.Equals(wanted.Name, own.Name, StringComparison.OrdinalIgnoreCase)) { return null; }
        if (wanted.Version != null && (wanted.Version < new Version(4, 1, 0, 0) || wanted.Version > own.Version)) { return null; }
        byte[] token = wanted.GetPublicKeyToken();
        if (token != null && token.Length > 0 && BitConverter.ToString(token) != BitConverter.ToString(own.GetPublicKeyToken())) { return null; }
        return have;
    }
}
'@

function Get-PCDoctorVectorsLibrary {
    # The bundled System.Numerics.Vectors.dll, read once and checked against
    # its pin in temperature-tools.json: @{ Path; Bytes }, or $null when it
    # is missing or not the pinned file.
    param([string]$ToolsDir = $script:LoadToolsDir)
    $pinFile = Join-Path $PSScriptRoot 'temperature-tools.json'
    try { $pins = Get-Content -LiteralPath $pinFile -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return $null }
    $pin = @($pins.libraries) | Where-Object { [string]$_.id -eq 'system.numerics.vectors' } | Select-Object -First 1
    if (-not $pin -or -not $pin.dll_sha256) { return $null }
    $name = (([string]$pin.dll) -split '/')[-1]
    if ($name -ne 'System.Numerics.Vectors.dll') { return $null }
    $path = Join-Path (Join-Path $ToolsDir 'lhm') $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $bytes = [System.IO.File]::ReadAllBytes($path) } catch { return $null }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') } finally { $sha.Dispose() }
    if ($hash -ne ([string]$pin.dll_sha256).ToUpperInvariant()) {
        Write-Verbose "$path is not the pinned file; not used."
        return $null
    }
    return [ordered]@{ Path = $path; Bytes = $bytes }
}

function Add-PCDoctorLoadKernel {
    # Compiles one kernel of the load test ('vector', 'vector4' or
    # 'scalar'); $true when its type is there. $false when this PowerShell
    # cannot build it (no Vector<T> on Windows PowerShell 5.1 without
    # System.Numerics.Vectors 4.1: the bundled copy is missing or not the
    # pinned file, and no other program put it in the GAC).
    param([ValidateSet('vector', 'vector4', 'scalar')][string]$Name)
    $typeName = $script:LoadKernelTypes[$Name]
    if ($typeName -as [type]) { return $true }
    $references = New-Object System.Collections.Generic.List[string]
    $compileFolder = $null
    if ($Name -ne 'scalar' -and $PSVersionTable.PSEdition -ne 'Core') {
        # Windows PowerShell 5.1 compiles with csc.exe, which needs the
        # assembly's file. On .NET Framework 4.6+ Vector4 is in
        # System.Numerics 4.0.0.0 (System.Numerics.Vectors 4.0.0.0 is only a
        # facade, not in the GAC: CI on 2026-12-19 fell back to scalar code
        # when only that was tried). Vector<T> is only in
        # System.Numerics.Vectors 4.1.x: the collector's own copy first,
        # then one in the GAC if another program put it there.
        if ($Name -eq 'vector') {
            $library = Get-PCDoctorVectorsLibrary
            if ($library) {
                try {
                    if (-not ('PCDoctorVectorsResolver' -as [type])) { Add-PCDoctorType -Source $script:LoadVectorsResolverSource }
                    Write-Verbose ('Bundled ' + [PCDoctorVectorsResolver]::Register($library.Bytes))
                    $reference = $library.Path
                    if (Test-PCDoctorAdmin) {
                        # As administrator, csc.exe reads the checked bytes
                        # from a folder only administrators can write, not
                        # from the collector's folder (a USB stick, Downloads).
                        $compileFolder = New-PCDoctorSecureFolder -Prefix 'pcdoctor-vec'
                        $reference = Join-Path $compileFolder 'System.Numerics.Vectors.dll'
                        [System.IO.File]::WriteAllBytes($reference, [byte[]]$library.Bytes)
                    }
                    $references.Add($reference)
                } catch {
                    Write-Verbose "The bundled System.Numerics.Vectors could not be loaded: $($_.Exception.Message)"
                }
            }
        }
        $names = $(if ($Name -eq 'vector') {
                @('System.Numerics.Vectors, Version=4.1.4.0', 'System.Numerics.Vectors, Version=4.1.3.0')
            } else {
                @('System.Numerics, Version=4.0.0.0', 'System.Numerics.Vectors, Version=4.0.0.0')
            })
        foreach ($assemblyName in $names) {
            if ($references.Count -gt 0) { break }
            try {
                $assembly = [System.Reflection.Assembly]::Load("$assemblyName, Culture=neutral, PublicKeyToken=b77a5c561934e089")
            } catch {
                try {
                    $assembly = [System.Reflection.Assembly]::Load("$assemblyName, Culture=neutral, PublicKeyToken=b03f5f7f11d50a3a")
                } catch {
                    Write-Verbose "$assemblyName is not on this PC: $($_.Exception.Message)"
                    continue
                }
            }
            if ($assembly.Location) { $references.Add($assembly.Location) }
        }
        if ($references.Count -eq 0) { return $false }
    }
    $source = $script:LoadKernelSources[$Name].Replace('//COMMON', $script:LoadKernelCommon)
    try {
        Add-PCDoctorType -Source $source -ReferencedAssemblies $references.ToArray() -Optimize
    } catch {
        Write-Verbose "The $Name load kernel did not compile: $($_.Exception.Message)"
        return $false
    } finally {
        if ($compileFolder) { Remove-Item -LiteralPath $compileFolder -Recurse -Force -ErrorAction SilentlyContinue }
    }
    return [bool]($typeName -as [type])
}

function Select-PCDoctorLoadKernel {
    # The kernel the load test runs: the widest that compiles here, uses
    # real vector instructions and gets exactly the scalar kernel's answer
    # (vector, then vector4, then scalar). Chosen once per session.
    if ($script:LoadKernel) { return $script:LoadKernel }
    if (-not ('PCDoctorLoadTest' -as [type])) { Add-PCDoctorType -Source $script:LoadTestSource -Optimize }
    if (-not (Add-PCDoctorLoadKernel -Name 'scalar')) { throw 'The load test could not be compiled.' }
    $scalar = $script:LoadKernelTypes.scalar -as [type]
    $chosen = $scalar
    foreach ($name in @('vector', 'vector4')) {
        if (-not (Add-PCDoctorLoadKernel -Name $name)) { continue }
        $candidate = $script:LoadKernelTypes[$name] -as [type]
        if (-not $candidate::Usable) { continue }
        if ([PCDoctorLoadTest]::Agree($candidate, $scalar)) { $chosen = $candidate; break }
        Write-Verbose "The $name load kernel gave a different answer from the scalar one; not used."
    }
    $script:LoadKernel = $chosen
    return $chosen
}

function Start-PCDoctorLoadTest {
    # Starts the load test on $Threads threads (default, 0: every logical
    # processor, in every processor group). Returns the number of threads.
    param([int]$Threads = 0)
    $kernel = Select-PCDoctorLoadKernel
    if ($Threads -le 0) { $Threads = [PCDoctorLoadTest]::LogicalProcessorCount() }
    return [PCDoctorLoadTest]::Start($Threads, $kernel)
}

function Get-PCDoctorLoadTestStatus {
    # Where the load test is now: seconds, units and errors per thread, the
    # first error's time (-1: none yet), and the kernel it runs (Load:
    # vector, vector4 or scalar; Lanes: numbers per instruction).
    if (-not ('PCDoctorLoadTest' -as [type])) { return $null }
    return [pscustomobject]@{
        Running           = [PCDoctorLoadTest]::Running
        Seconds           = [PCDoctorLoadTest]::Seconds
        Units             = [long[]][PCDoctorLoadTest]::Units()
        Errors            = [long[]][PCDoctorLoadTest]::Errors()
        FirstErrorSeconds = [PCDoctorLoadTest]::FirstErrorSeconds
        Load              = [PCDoctorLoadTest]::Kernel
        Lanes             = [PCDoctorLoadTest]::Lanes
        LoadVersion       = $script:LoadTestVersion
    }
}

function ConvertTo-PCDoctorLoadTestExtra {
    # The load test's own figures for the live "sensor" line: load_test (0
    # none, 1 CPU test, 2 power test), load_test_errors,
    # load_test_units_per_s and load_test_seconds_left. The live page takes
    # numbers up to a million; a CPU that fails every unit passes that within
    # a minute, so the error count sent stops at 999999 instead of
    # disappearing (the saved run has the full count).
    param($Status, [string]$Kind = 'cpu', [int]$LoadSeconds = 300)
    $extra = [ordered]@{ load_test = 0 }
    if (-not $Status) { return $extra }
    $units = [long]0
    foreach ($count in @($Status.Units)) { $units += [long]$count }
    $errors = [long]0
    foreach ($count in @($Status.Errors)) { $errors += [long]$count }
    $seconds = [double]$Status.Seconds
    $extra.load_test = $(if ($Kind -eq 'power') { 2 } else { 1 })
    $extra.load_test_errors = [math]::Min([double]$errors, 999999.0)
    $extra.load_test_units_per_s = $(if ($seconds -gt 0) { [double]$units / $seconds } else { 0.0 })
    $extra.load_test_seconds_left = [math]::Max(0.0, [double]$LoadSeconds - $seconds)
    return $extra
}

function Get-PCDoctorLoadTestErrorCount {
    # All threads' errors so far, as one Int64.
    param($Status)
    $errors = [long]0
    if ($Status) { foreach ($count in @($Status.Errors)) { $errors += [long]$count } }
    return $errors
}

function Stop-PCDoctorLoadTest {
    # Stops every thread (waits up to 5 s each) and returns the final status.
    if (-not ('PCDoctorLoadTest' -as [type])) { return $null }
    [PCDoctorLoadTest]::Stop()
    return (Get-PCDoctorLoadTestStatus)
}

# One PC Doctor monitor at a time is responsible for a temperature driver it
# installed: a machine-wide lock (a named mutex, Windows frees it when its
# holder ends) held from before the leftover cleanup until the driver is
# removed. Without it a second monitor started next to the first would take
# the first one's driver for a leftover and remove it, and the first one would
# remove the driver the second was reading through.
$script:DriverLockName = 'Global\PCDoctorTemperatureDriver'

function Enter-PCDoctorDriverLock {
    # Takes the lock, waiting up to $WaitMilliseconds. Returns @{ Mutex;
    # Busy }: Mutex is set when this process holds it, Busy when another
    # holds it. When the lock cannot be made at all both are empty and the
    # caller goes on as before the lock existed.
    param([int]$WaitMilliseconds = 0, [string]$Name = $script:DriverLockName)
    $mutex = $null
    try { $mutex = New-Object System.Threading.Mutex($false, $Name) } catch { return [pscustomobject]@{ Mutex = $null; Busy = $false } }
    $owned = $false
    try { $owned = $mutex.WaitOne($WaitMilliseconds) } catch {
        # Abandoned: its holder ended without letting go. It is ours now.
        $inner = $_.Exception
        while ($inner) {
            if ($inner -is [System.Threading.AbandonedMutexException]) { $owned = $true; break }
            $inner = $inner.InnerException
        }
    }
    if ($owned) { return [pscustomobject]@{ Mutex = $mutex; Busy = $false } }
    $mutex.Dispose()
    return [pscustomobject]@{ Mutex = $null; Busy = $true }
}

function Exit-PCDoctorDriverLock {
    # Lets go of a lock from Enter-PCDoctorDriverLock. Safe to call twice.
    param($Lock)
    if (-not $Lock -or -not $Lock.Mutex) { return }
    try { $Lock.Mutex.ReleaseMutex() } catch { }
    try { $Lock.Mutex.Dispose() } catch { }
    $Lock.Mutex = $null
}

# Removes the temperature driver if the monitor's window is closed instead
# of stopped with Q or Ctrl+C (closing a console window does not run the
# script's cleanup). It waits, hidden and as administrator, for the monitor
# to end; then, only if PawnIO is still there and the marker says PC Doctor
# installed it, removes it as the collector does. It runs from its own
# folder that only administrators can open, with its own checked copy of
# this module, and deletes that folder at the end.
$script:DriverGuardScript = @'
param([int]$ParentId, [string]$ModulePath, [string]$Installer, [string]$DriverFolder, [string]$LockName)
$ErrorActionPreference = 'Continue'
try { (Get-Process -Id $ParentId -ErrorAction Stop).WaitForExit() } catch { }
$lock = $null
try {
    Import-Module $ModulePath -DisableNameChecking -ErrorAction Stop
    # The monitor held the driver lock; it is free now. If a new monitor
    # took it first, that one removes what is left at its start, and this
    # guard must not touch the driver it may have installed since.
    $mine = $true
    if ($LockName) {
        $lock = Enter-PCDoctorDriverLock -Name $LockName -WaitMilliseconds 2000
        $mine = -not $lock.Busy
    }
    if ($mine) {
        # The temperature reader ends by itself once the monitor is gone;
        # PawnIO cannot be removed while it still holds the driver.
        Start-Sleep -Seconds 3
        $copy = $null
        if ($Installer -and (Test-Path -LiteralPath $Installer)) { $copy = $Installer }
        foreach ($try in 1..2) {
            if (-not (Test-PCDoctorPawnIOLeftBehind)) { break }
            $left = Uninstall-PCDoctorPawnIO -Installer $copy
            if ($left.clean) { break }
            Start-Sleep -Seconds 5
        }
    }
} catch { }
try { Exit-PCDoctorDriverLock -Lock $lock } catch { }
Set-Location -LiteralPath ([Environment]::SystemDirectory)
foreach ($folder in @($DriverFolder, (Split-Path -Parent $PSCommandPath))) {
    if (-not $folder) { continue }
    foreach ($try in 1..10) {
        try { if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Stop }; break } catch { Start-Sleep -Seconds 1 }
    }
}
'@

function Start-PCDoctorDriverGuard {
    # Starts the guard above for this process. Returns its process, or $null.
    param([string]$Installer, [string]$DriverFolder)
    $module = $ExecutionContext.SessionState.Module.Path
    if (-not $module -or -not (Test-Path -LiteralPath $module)) { return $null }
    $folder = $null
    try {
        $folder = New-PCDoctorSecureFolder -Prefix 'pcdoctor-guard'
        $moduleCopy = Join-Path $folder 'PCDoctorCollector.psm1'
        Copy-Item -LiteralPath $module -Destination $moduleCopy -Force
        $guard = Join-Path $folder 'guard.ps1'
        [System.IO.File]::WriteAllText($guard, $script:DriverGuardScript, (New-Object System.Text.UTF8Encoding($false)))
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $guard),
            '-ParentId', [string]$PID, '-ModulePath', ('"{0}"' -f $moduleCopy))
        if ($Installer) { $arguments += @('-Installer', ('"{0}"' -f $Installer)) }
        if ($DriverFolder) { $arguments += @('-DriverFolder', ('"{0}"' -f $DriverFolder)) }
        $arguments += @('-LockName', $script:DriverLockName)
        $windowsPowerShell = Join-Path (Get-PCDoctorSystemFolder) 'WindowsPowerShell\v1.0\powershell.exe'
        return (Start-Process -FilePath $windowsPowerShell -ArgumentList $arguments -WorkingDirectory $folder -WindowStyle Hidden -PassThru -ErrorAction Stop)
    } catch {
        if ($folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
        return $null
    }
}

function Open-PCDoctorSensorSource {
    # Decides where the monitor's readings come from, as a capture does:
    # LibreHardwareMonitor's web server if it runs, else LibreHardwareMonitorLib
    # through PawnIO (already installed, or installed now when allowed), else
    # Windows' own counters and nvidia-smi. $Ask is called with 'install' or
    # 'download' when a question is needed and returns $true for a yes; give
    # none to ask nothing. Messages go to $Log. -DriverBusy: another PC
    # Doctor window holds the driver lock (Enter-PCDoctorDriverLock), so the
    # driver is left to it. Returns the state the other sensor functions
    # take; Close-PCDoctorSensorSource undoes it. If this stops halfway (an
    # error, or Ctrl+C during the install or the 45-second wait for the
    # reader), what it had set up, the driver included, is undone here: the
    # caller never got the state to undo it with.
    param(
        [string]$CollectorDir,
        [string]$LhmUrl = 'http://localhost:8085',
        [switch]$InstallDriver,
        [switch]$NoDriver,
        [switch]$NoDownload,
        [switch]$Elevated,
        [switch]$OnArm,
        [switch]$DriverBusy,
        [scriptblock]$Ask,
        [System.Collections.Generic.List[string]]$Log = (New-Object System.Collections.Generic.List[string])
    )
    $state = [ordered]@{
        Source = $null; GpuPrefix = $null; Reader = $null; Driver = $null; Secure = $null; Guard = $null
        NvidiaSmi = $null; Reason = $null; LhmUrl = $LhmUrl; Log = $Log; ReaderRestarted = $null
    }
    $finished = $false
    try {
    $first = Get-PCDoctorLhmSensors -Url $LhmUrl
    if ($first) {
        $state.Source = 'librehardwaremonitor'
        $state.GpuPrefix = Select-PCDoctorGpuPrefix $first
        $Log.Add('Sensors: LibreHardwareMonitor')
        $finished = $true
        return $state
    }
    $tools = $null
    $canFetch = $false
    if ($DriverBusy) { $NoDriver = [switch]$true }
    if (-not $NoDriver) {
        $tools = Get-PCDoctorTemperatureTools -CollectorDir $CollectorDir
        $canFetch = (-not $tools) -and (-not $NoDownload) -and
            (Test-Path -LiteralPath (Join-Path $CollectorDir 'temperature-tools.json')) -and
            (Test-Path -LiteralPath (Join-Path $CollectorDir 'Get-TemperatureTools.ps1'))
    }
    if ($tools -and $tools.Problem) { $Log.Add('WARNING: ' + $tools.Problem); $tools = $null; $canFetch = $false }
    if ($DriverBusy) { $state.Reason = 'another PC Doctor window is using the temperature driver' }
    elseif ($NoDriver) { $state.Reason = 'the temperature driver was switched off' }
    elseif (-not ($tools -or $canFetch)) { $state.Reason = 'the temperature driver files are not in this folder' }
    elseif ($OnArm) { $state.Reason = 'the temperature driver is for x64 PCs; this PC has an ARM processor' }
    elseif (-not $Elevated) { $state.Reason = 'reading it needs administrator rights' }
    if (($tools -or $canFetch) -and $Elevated -and -not $OnArm) {
        $already = Test-PCDoctorPawnIOInstalled
        $driver = [ordered]@{
            name = 'PawnIO'; version = $(if ($tools) { $tools.Version }); already_installed = $already
            asked = $false; installed_by_collector = $false; removed = $null; package = $null
            installer_path = $null; files_fetched = $false; install_started = $false; secure_folder = $null
        }
        $state.Driver = $driver
        $use = $already
        if (-not $already) {
            if ($InstallDriver) { $use = $true }
            elseif ($Ask) {
                $driver.asked = $true
                $use = [bool](& $Ask 'install')
                if (-not $use) { $state.Reason = 'the temperature driver was not allowed' }
            } else { $state.Reason = 'the temperature driver is only installed when you allow it' }
        }
        if ($use -and $already -and -not $tools) {
            if ($InstallDriver) { $use = $true }
            elseif ($Ask) {
                $driver.asked = $true
                $use = [bool](& $Ask 'download')
                if (-not $use) { $state.Reason = 'the reader files were not downloaded' }
            } else { $use = $false; $state.Reason = 'the reader files are not in this folder' }
        }
        if ($use -and -not $tools) {
            $Log.Add('Fetching the temperature driver files (every file is checked) ...')
            try { & (Join-Path $CollectorDir 'Get-TemperatureTools.ps1') *>&1 | ForEach-Object { $Log.Add("Get-TemperatureTools: $_") } } catch { $Log.Add("Get-TemperatureTools: $($_.Exception.Message)") }
            $tools = Get-PCDoctorTemperatureTools -CollectorDir $CollectorDir
            if ($tools -and $tools.Problem) { $Log.Add('WARNING: ' + $tools.Problem); $tools = $null }
            if ($tools) { $driver.version = $tools.Version; $driver.files_fetched = $true }
            else { $state.Reason = 'the temperature driver files could not be fetched'; $use = $false }
        }
        if ($use) {
            try {
                $state.Secure = Copy-PCDoctorTemperatureTools -Tools $tools
                $driver.secure_folder = $state.Secure.Folder
                $driver.installer_path = $state.Secure.Installer
            } catch {
                $state.Reason = "the temperature files did not pass their checks ($($_.Exception.Message))"
                $use = $false
            }
        }
        if ($use -and -not $already) {
            # The guard first: closing the window during the install or
            # later must not leave the driver behind.
            $state.Guard = Start-PCDoctorDriverGuard -Installer $state.Secure.Installer -DriverFolder $state.Secure.Folder
            if (-not $state.Guard) { $Log.Add('WARNING: the guard that removes the driver if this window is closed could not be started. Stop the monitor with Q or Ctrl+C, not by closing the window.') }
            $Log.Add("Installing the temperature driver (PawnIO $($tools.Version)) ...")
            $driver.install_started = $true
            $package = Install-PCDoctorPawnIO -Installer $state.Secure.Installer
            if ($package) { $driver.installed_by_collector = $true; $driver.package = $package }
            else { $state.Reason = 'the temperature driver (PawnIO) could not be installed'; $use = $false }
        }
        if ($use) {
            $state.Reader = Start-PCDoctorLhmReader -LibraryDir $state.Secure.LibraryDir -Folder $state.Secure.Folder
            $wait = [System.Diagnostics.Stopwatch]::StartNew()
            while ($state.Reader -and -not $first -and $wait.Elapsed.TotalSeconds -lt 45) {
                Start-Sleep -Milliseconds 500
                $first = Get-PCDoctorLhmReaderSensors -Reader $state.Reader
                if (-not $first -and $state.Reader.Process.HasExited) { break }
            }
            if ($first) {
                $state.Source = 'librehardwaremonitorlib'
                $state.GpuPrefix = Select-PCDoctorGpuPrefix $first
                $Log.Add('Sensors: LibreHardwareMonitorLib through PawnIO')
            } else {
                $state.Reason = 'the temperature reader gave no sensors ({0})' -f (Get-PCDoctorLhmReaderProblem -Reader $state.Reader)
                $null = Close-PCDoctorSensorSource -State $state
            }
        } elseif ($state.Secure -and -not $driver.install_started) {
            Remove-Item -LiteralPath $state.Secure.Folder -Recurse -Force -ErrorAction SilentlyContinue
            $driver.secure_folder = $null
        }
    }
    if ($state.Source -ne 'librehardwaremonitorlib') {
        $state.NvidiaSmi = Find-PCDoctorNvidiaSmi -Elevated:$Elevated
        $state.Source = $(if ($state.NvidiaSmi) { 'windows+nvidia-smi' } else { 'windows' })
        if (-not $state.Reason) { $state.Reason = 'no temperature source answered' }
        $Log.Add("WARNING: There is no CPU temperature: $($state.Reason). LibreHardwareMonitor with Options > Remote Web Server > Run also works.")
    }
    $finished = $true
    return $state
    } finally {
        if (-not $finished) { $null = Close-PCDoctorSensorSource -State $state }
    }
}

function Read-PCDoctorSensorSample {
    # One reading: @{ Sample = <the sensors.csv columns>; Sensors = <every
    # sensor, for the live sensor list, or $null with Windows' counters> }.
    # Columns LibreHardwareMonitor leaves empty are filled from Windows' CPU
    # counter, as in a capture. A temperature reader that ended (it stops
    # after 3 hours) is started again, at most once a minute.
    param($State)
    $sensors = $null
    if ($State.Source -eq 'librehardwaremonitor') {
        $sensors = Get-PCDoctorLhmHardwareSensors -Url $State.LhmUrl
    } elseif ($State.Source -eq 'librehardwaremonitorlib') {
        $sensors = Get-PCDoctorLhmReaderSensors -Reader $State.Reader
        if (-not $sensors -and $State.Reader -and $State.Reader.Process.HasExited -and $State.Secure -and
            ($null -eq $State.ReaderRestarted -or ((Get-Date) - $State.ReaderRestarted).TotalSeconds -gt 60)) {
            $State.ReaderRestarted = Get-Date
            Stop-PCDoctorLhmReader -Reader $State.Reader
            $State.Reader = Start-PCDoctorLhmReader -LibraryDir $State.Secure.LibraryDir -Folder $State.Secure.Folder
            $State.Log.Add('The temperature reader had ended and was started again.')
        }
    } else {
        return @{ Sample = (Get-PCDoctorWindowsSample -NvidiaSmi $State.NvidiaSmi); Sensors = $null }
    }
    $sample = ConvertTo-PCDoctorSample -Sensors $sensors -GpuPrefix $State.GpuPrefix
    if (Test-PCDoctorSampleNeeds -Sample $sample -Columns (Get-PCDoctorWindowsCpuColumns)) {
        $sample = (Merge-PCDoctorSample -Sample $sample -Fallback (Get-PCDoctorWindowsCpuReading)).Sample
    }
    return @{ Sample = $sample; Sensors = $sensors }
}

function Close-PCDoctorSensorSource {
    # Ends the temperature reader and removes the driver if the monitor
    # installed it, then deletes the secure folder. Safe to call twice.
    # Returns $false only when the driver could not be removed completely.
    param($State)
    if (-not $State) { return $true }
    if ($State.Reader) { Stop-PCDoctorLhmReader -Reader $State.Reader; $State.Reader = $null }
    $clean = $true
    $driver = $State.Driver
    if ($driver -and ($driver.installed_by_collector -or $driver.install_started) -and -not $driver.already_installed -and $null -eq $driver.removed) {
        $State.Log.Add('Removing the temperature driver (PawnIO) ...')
        $left = Uninstall-PCDoctorPawnIO -Installer $driver.installer_path -Inf $driver.package
        $driver.removed = [bool]$left.clean
        $clean = [bool]$left.clean
        if ($left.clean) { $State.Log.Add('The temperature driver is removed: nothing of it is left on this PC.') }
        else { $State.Log.Add('WARNING: The temperature driver (PawnIO) could not be removed completely. PC Doctor tries again on its next run as administrator; or remove it in Settings > Apps > Installed apps > PawnIO.') }
    }
    if ($driver -and $driver.secure_folder) {
        Remove-Item -LiteralPath $driver.secure_folder -Recurse -Force -ErrorAction SilentlyContinue
        $driver.secure_folder = $null
    }
    return $clean
}

function New-PCDoctorLiveClient {
    # Sends live lines to a PC Doctor server in the background, so the
    # monitor never waits on the network: Send-PCDoctorLiveBatch queues
    # lines and starts a POST when none is running. $null for an address
    # Test-PCDoctorLiveUrl refuses.
    param([string]$Url)
    if (-not (Test-PCDoctorLiveUrl -Url $Url)) { return $null }
    Enable-PCDoctorModernTls
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    # This PC and the local network: never through a proxy.
    if ($Url -cmatch '^http://') { $handler.UseProxy = $false }
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(10)
    return [pscustomobject]@{
        Url = $Url; Client = $client; Queue = (New-Object System.Collections.Generic.List[string])
        Task = $null; InFlight = 0; Sent = 0; Problem = $null; Gone = $false
    }
}

function Send-PCDoctorLiveBatch {
    # Queues $Lines (at most 600 wait; the oldest go first) and, when no
    # request is running, sends what waits (at most 400,000 bytes of UTF-8,
    # under the server's 512 KB; counted in bytes, since a name with accents
    # or Asian characters takes 2 or 3 bytes a character). Reads the answer
    # of the last request: a 404 means the session has ended or expired
    # (Gone).
    param($Live, [string[]]$Lines = @())
    if (-not $Live) { return }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $maxBytes = 400000
    # A line that could never fit is left out instead of being refused by
    # the server together with everything sent with it.
    foreach ($line in @($Lines)) { if ($line -and $utf8.GetByteCount($line) -lt $maxBytes) { $Live.Queue.Add($line) } }
    while ($Live.Queue.Count -gt 600) { $Live.Queue.RemoveAt(0) }
    if ($Live.Task) {
        if (-not $Live.Task.IsCompleted) { return }
        $task = $Live.Task
        $Live.Task = $null
        if ($task.Status -eq 'RanToCompletion') {
            $code = [int]$task.Result.StatusCode
            if ($code -eq 404) { $Live.Gone = $true; $Live.Problem = 'the live session has ended or expired' }
            elseif ($task.Result.IsSuccessStatusCode) { $Live.Sent += $Live.InFlight; $Live.Problem = $null }
            else { $Live.Problem = "the dashboard answered $code" }
            $task.Result.Dispose()
        } else {
            $message = 'it could not be reached'
            try { if ($task.Exception) { $message = $task.Exception.GetBaseException().Message } } catch { }
            $Live.Problem = ConvertTo-PCDoctorPrintable -Text $message -MaxLength 200
        }
    }
    if ($Live.Gone -or $Live.Queue.Count -eq 0) { return }
    $body = New-Object System.Text.StringBuilder
    $taken = 0
    $bytes = 0
    foreach ($line in $Live.Queue) {
        $size = $utf8.GetByteCount($line) + 1
        if ($taken -gt 0 -and ($bytes + $size) -gt $maxBytes) { break }
        [void]$body.Append($line).Append("`n")
        $bytes += $size
        $taken++
    }
    $Live.Queue.RemoveRange(0, $taken)
    $content = New-Object System.Net.Http.StringContent($body.ToString(), $utf8, 'application/x-ndjson')
    $Live.InFlight = $taken
    try { $Live.Task = $Live.Client.PostAsync($Live.Url, $content) } catch { $Live.Problem = 'it could not be reached' }
}

function Close-PCDoctorLiveClient {
    # Waits up to 3 s for the last request, sends {"type":"end"} (waiting up
    # to 3 s more), and lets the connection go.
    param($Live)
    if (-not $Live) { return }
    try {
        if ($Live.Task) { $null = $Live.Task.Wait(3000) }
        Send-PCDoctorLiveBatch -Live $Live -Lines @('{"type":"end"}')
        if ($Live.Task) { $null = $Live.Task.Wait(3000) }
    } catch { }
    try { $Live.Client.Dispose() } catch { }
}

function Get-PCDoctorProcessUsage {
    # CPU seconds used so far and the peak working set of one process, or $null
    # when it cannot be read. An exited process still answers if its handle was
    # kept (the caller touched .Handle while it ran). Never throws.
    [CmdletBinding()]
    param($Process)
    if (-not $Process) { return $null }
    $cpu = $null
    $peak = $null
    try { $cpu = [double]$Process.TotalProcessorTime.TotalSeconds } catch { }
    try { $peak = [double]$Process.PeakWorkingSet64 } catch { }
    if ($null -eq $cpu) { return $null }
    return [pscustomobject]@{ CpuSeconds = $cpu; PeakWorkingSetBytes = $peak }
}

function ConvertTo-PCDoctorOverheadEntry {
    # One process's cost over the capture: CPU seconds, average % of one core,
    # average % of the whole CPU, peak memory. $null when the end reading is missing.
    [CmdletBinding()]
    param(
        $StartCpuSeconds,
        $EndCpuSeconds,
        [double]$Seconds,
        [int]$ProcessorCount,
        $PeakWorkingSetBytes
    )
    if ($null -eq $EndCpuSeconds) { return $null }
    $start = $(if ($null -eq $StartCpuSeconds) { 0.0 } else { [double]$StartCpuSeconds })
    $used = [math]::Max(0.0, ([double]$EndCpuSeconds) - $start)
    $cores = [math]::Max(1, $ProcessorCount)
    $corePct = 0.0
    if ($Seconds -gt 0) { $corePct = 100.0 * $used / $Seconds }
    $peakMb = $null
    if ($null -ne $PeakWorkingSetBytes -and [double]$PeakWorkingSetBytes -gt 0) { $peakMb = [math]::Round(([double]$PeakWorkingSetBytes) / 1MB, 2) }
    return [ordered]@{
        cpu_seconds         = [math]::Round($used, 2)
        avg_core_pct        = [math]::Round($corePct, 2)
        avg_total_pct       = [math]::Round($corePct / $cores, 2)
        peak_working_set_mb = $peakMb
    }
}

function ConvertTo-PCDoctorOverhead {
    # The manifest's capture.overhead from per-process entries (each from
    # ConvertTo-PCDoctorOverheadEntry, or $null when that process was not there).
    [CmdletBinding()]
    param(
        [double]$Seconds,
        [int]$ProcessorCount,
        $Collector,
        $PresentMon,
        $TemperatureReader
    )
    $total = 0.0
    foreach ($entry in @($Collector, $PresentMon, $TemperatureReader)) {
        if ($entry) { $total += [double]$entry.avg_total_pct }
    }
    return [ordered]@{
        seconds             = [math]::Round([math]::Max(0.0, $Seconds), 1)
        logical_processors  = [math]::Max(1, $ProcessorCount)
        collector           = $Collector
        presentmon          = $PresentMon
        temperature_reader  = $TemperatureReader
        total_avg_total_pct = [math]::Round($total, 2)
    }
}

Export-ModuleMember -Function *-PCDoctor*
