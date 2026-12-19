# PC Doctor startup programs and background load - functions.
#
# Used by Collect-PCDoctor.ps1 on every check, for the classic "my PC is
# slow" job: what starts with Windows, and which programs were busiest when
# PC Doctor looked. It only reads; nothing on the PC changes.
#
# Needs PCDoctorCollector.psm1 imported first (Protect-PCDoctorText,
# Get-PCDoctorCim), as PCDoctorBattery.psm1 does.
#
# What starts with Windows:
#   - the Run and RunOnce registry keys (HKLM, HKLM WOW6432Node, HKCU), with
#     Task Manager's on/off switch from the StartupApproved keys;
#   - the Startup folders (the user's and the one for all users);
#   - scheduled tasks outside \Microsoft\ that run at sign-in or at start-up;
#   - running services set to Automatic whose program is not Microsoft's.
#
# What is kept per item (docs/run-format.md, specs.json startup): its name
# (the registry value, shortcut, task or service name, scrubbed), where it is
# started from, whether it is on, the program's FILE NAME only, the kind of
# folder it is in (windows, program_files, appdata, temp, ...), its publisher
# from the signature or the file's version info, and whether it is signed.
# Never kept: any folder path, the command line or its arguments, user names,
# account SIDs. The folder kind is worked out here from the full path, which
# is then thrown away.
#
# The busiest programs: two readings of every process one second apart. Per
# program name: how many copies, CPU use in that second and memory in use.
# Names only, never a command line, window title or path.
#
# Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file plain ASCII.

$ErrorActionPreference = 'Continue'

# A PC with more than this many startup items is listed up to here; the
# result says how many there were.
$script:StartupMaxItems = 150
# Signature checks take a moment each: at most this many per run.
$script:StartupMaxSignatureChecks = 80
# Busiest programs kept: this many by CPU and this many by memory.
$script:StartupTopProcesses = 10
$script:StartupSampleMilliseconds = 1000
$script:StartupFileCache = @{}
$script:StartupSignatureChecks = 0

$script:StartupRunKey = 'Software\Microsoft\Windows\CurrentVersion\Run'
$script:StartupRunOnceKey = 'Software\Microsoft\Windows\CurrentVersion\RunOnce'
$script:StartupRun32Key = 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
$script:StartupRunOnce32Key = 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce'
$script:StartupApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
# Programs that run another program's file: the file they run is the item.
$script:StartupHosts = @('rundll32.exe', 'regsvr32.exe')

function ConvertTo-PCDoctorStartupText {
    # A name from Windows (registry value, shortcut, task, service, publisher,
    # process): no control or direction characters, no account SID, scrubbed
    # like other text from Windows, capped. $null when nothing is left.
    param([string]$Text, [int]$MaxLength = 80)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text -replace '[\p{Cc}\p{Cf}]', ' '
    # Task names often end in the account's SID ("...Task-S-1-5-21-...-1001").
    $clean = $clean -replace '(?i)S-1-5-21(?:-\d+){1,6}', '<sid>'
    $clean = $clean -replace '(?i)S-1-(?:\d+-){2,}\d+', '<sid>'
    $clean = Protect-PCDoctorText -Text $clean -MaxLength $MaxLength
    $clean = ($clean -replace '\s{2,}', ' ').Trim()
    if ($clean.Length -eq 0) { return $null }
    return $clean
}

function Get-PCDoctorStartupCommandFile {
    # The program a command line starts, as a path (or a bare file name when
    # the command gives no folder). Environment variables are expanded. For
    # rundll32 and regsvr32 the DLL they run is the program. $null when there
    # is nothing to read.
    #   "C:\Program Files\A\a.exe" /min        -> C:\Program Files\A\a.exe
    #   C:\Program Files\A\a.exe /min          -> C:\Program Files\A\a.exe
    #   rundll32.exe C:\x\b.dll,Start          -> C:\x\b.dll
    #   C:\Users\Sam Example\x\Update --run    -> C:\Users\Sam Example\x\Update
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $null }
    $text = [Environment]::ExpandEnvironmentVariables($CommandLine.Trim())
    $text = $text -replace '^\\\?\?\\', ''
    $rest = ''
    if ($text.StartsWith('"')) {
        $end = $text.IndexOf('"', 1)
        if ($end -lt 0) { $path = $text.Substring(1) } else {
            $path = $text.Substring(1, $end - 1)
            $rest = $text.Substring($end + 1)
        }
    } elseif ($text -match '^(?<p>(?:(?!\s(?:--?|/)[A-Za-z]).)+?\.(?:exe|com|bat|cmd|vbs|vbe|js|jse|wsf|ps1|scr|pif|dll|cpl|msc|lnk|url|hta|jar))(?=\s|,|$)') {
        # Not past a switch: in "...\Update --processStart a.exe" the
        # ".exe" is an argument's.
        $path = $Matches['p']
        $rest = $text.Substring($path.Length)
    } else {
        # No known extension: a full path runs on over spaces up to the last
        # word that still has a folder in it, before any switch or new path
        # ("C:\Users\Sam Example\tool\run -q"). Cutting at the first space
        # would keep "C:\Users\Sam" and the user's name as the file name.
        [string[]]$words = $text -split '\s+'
        $last = 0
        if ($text -match '^(?:[A-Za-z]:\\|\\\\)') {
            for ($i = 1; $i -lt $words.Count; $i++) {
                if ($words[$i] -match '^(?:--?[A-Za-z]|/[A-Za-z]|"|[A-Za-z]:|\\\\)') { break }
                if ($words[$i].Contains('\')) { $last = $i }
            }
        }
        $path = [string]::Join(' ', $words, 0, $last + 1)
        $rest = ' ' + [string]::Join(' ', $words, $last + 1, $words.Count - $last - 1)
    }
    $path = $path.Trim()
    if ($path.Length -eq 0) { return $null }
    $leaf = ($path -split '[\\/]')[-1].ToLowerInvariant()
    if ($script:StartupHosts -contains $leaf) {
        $inner = $rest.Trim()
        # rundll32's own switches ("/s", "-n") come before the DLL.
        while ($inner -match '^[/-][A-Za-z]+\s+(?<more>.*)$') { $inner = $Matches['more'] }
        if ($inner.StartsWith('"')) {
            $end = $inner.IndexOf('"', 1)
            if ($end -gt 1) { return $inner.Substring(1, $end - 1).Trim() }
        } elseif ($inner -match '^(?<dll>.+?\.(?:dll|cpl|ocx|exe))(?=\s|,|$)') {
            return $Matches['dll']
        } elseif ($inner -match '^(?<dll>[^,\s]+)') {
            return $Matches['dll']
        }
    }
    return $path
}

function Test-PCDoctorStartupUnder {
    # Is the lower-case path $Lower inside $Folder?
    param([string]$Lower, [string]$Folder)
    if ([string]::IsNullOrWhiteSpace($Folder)) { return $false }
    $base = $Folder.Trim().TrimEnd('\').ToLowerInvariant() + '\'
    return $Lower.StartsWith($base)
}

function Get-PCDoctorStartupFolderKind {
    # The kind of folder a program is in, from its full path: temp, windows,
    # program_files, programdata, appdata, user_folder (Desktop, Downloads and
    # the rest of a user's folders), other, or unknown (no folder given). The
    # path itself is never kept. $Folders holds the PC's own folders: Windows,
    # ProgramFiles, ProgramFilesX86, ProgramData, UserProfile, Temp (any may be
    # missing).
    param([string]$Path, [hashtable]$Folders = @{})
    if ([string]::IsNullOrWhiteSpace($Path)) { return 'unknown' }
    $lower = ($Path.Trim() -replace '/', '\').ToLowerInvariant()
    if ($lower -notmatch '^(?:[a-z]:\\|\\\\)') { return 'unknown' }
    if ($lower -match '\\appdata\\local\\temp\\' -or $lower -match '^[a-z]:\\(?:windows\\)?temp\\' -or (Test-PCDoctorStartupUnder $lower $Folders['Temp'])) { return 'temp' }
    if ((Test-PCDoctorStartupUnder $lower $Folders['Windows']) -or $lower -match '^[a-z]:\\windows\\') { return 'windows' }
    if ((Test-PCDoctorStartupUnder $lower $Folders['ProgramFiles']) -or (Test-PCDoctorStartupUnder $lower $Folders['ProgramFilesX86']) -or $lower -match '^[a-z]:\\program files(?: \(x86\))?\\') { return 'program_files' }
    if ((Test-PCDoctorStartupUnder $lower $Folders['ProgramData']) -or $lower -match '^[a-z]:\\programdata\\') { return 'programdata' }
    $userHome = [string]$Folders['UserProfile']
    if ($userHome -and (Test-PCDoctorStartupUnder $lower ($userHome.TrimEnd('\') + '\AppData'))) { return 'appdata' }
    if ($lower -match '^[a-z]:\\users\\[^\\]+\\appdata\\') { return 'appdata' }
    if ((Test-PCDoctorStartupUnder $lower $userHome) -or $lower -match '^[a-z]:\\users\\') { return 'user_folder' }
    return 'other'
}

function Get-PCDoctorStartupFolders {
    # The PC's folders, for Get-PCDoctorStartupFolderKind.
    $folders = @{}
    try { $folders['Windows'] = [Environment]::GetFolderPath('Windows') } catch { }
    try { $folders['ProgramFiles'] = [Environment]::GetFolderPath('ProgramFiles') } catch { }
    try { $folders['ProgramFilesX86'] = [Environment]::GetFolderPath('ProgramFilesX86') } catch { }
    try { $folders['ProgramData'] = [Environment]::GetFolderPath('CommonApplicationData') } catch { }
    try { $folders['UserProfile'] = [Environment]::GetFolderPath('UserProfile') } catch { }
    try { $folders['Temp'] = [System.IO.Path]::GetTempPath() } catch { }
    return $folders
}

function Test-PCDoctorStartupApproved {
    # Task Manager's on/off switch for a startup item: a StartupApproved value
    # whose first byte is even (02, 06) is on, odd (03, 07) is off. $null
    # when there is no value (the item is on: Windows has not recorded a
    # change).
    param($Data)
    if ($null -eq $Data) { return $null }
    $bytes = @($Data)
    if ($bytes.Count -eq 0) { return $null }
    try { $first = [int]$bytes[0] } catch { return $null }
    return (($first -band 1) -eq 0)
}

function Get-PCDoctorStartupPublisherFromSubject {
    # "CN=Contoso Ltd, O=Contoso Ltd, L=Town, C=US" -> "Contoso Ltd": the
    # organisation, else the common name.
    param([string]$Subject)
    if ([string]::IsNullOrWhiteSpace($Subject)) { return $null }
    if ($Subject -match '(?:^|,\s*)O="?(?<v>[^",]+)') { return $Matches['v'].Trim() }
    if ($Subject -match '(?:^|,\s*)CN="?(?<v>[^",]+)') { return $Matches['v'].Trim() }
    return $null
}

function Test-PCDoctorStartupMicrosoft {
    # Is this publisher Microsoft (Windows' own programs and Microsoft's apps)?
    param([string]$Publisher)
    if ([string]::IsNullOrWhiteSpace($Publisher)) { return $false }
    return ($Publisher.Trim() -match '^Microsoft(?: Corporation| Windows| Corp\.?)?(?:$|[ ,])')
}

function Select-PCDoctorStartupPublisher {
    # The publisher to show: the file's own company name, else its signer.
    # Drivers' helper programs in the driver store (Realtek's
    # RtkAudUService64.exe, AMD's AMDNoiseSuppression.exe) are signed by
    # Microsoft's hardware compatibility signer, so the signer named them
    # "Microsoft Corporation" on a real PC (2026-12-18). The company name is
    # the file's own claim, so a file that claims Microsoft but has a valid
    # signature from someone else gets the signer.
    param([string]$Company, [string]$Signer)
    $hasCompany = -not [string]::IsNullOrWhiteSpace($Company)
    $hasSigner = -not [string]::IsNullOrWhiteSpace($Signer)
    if (-not $hasCompany) {
        if ($hasSigner) { return $Signer }
        return $null
    }
    if ($hasSigner -and (Test-PCDoctorStartupMicrosoft -Publisher $Company) -and -not (Test-PCDoctorStartupMicrosoft -Publisher $Signer)) { return $Signer }
    return $Company
}

function Get-PCDoctorStartupFileFacts {
    # What the program's file says about itself: found (true, false when the
    # file is not there, $null when it could not be looked at), publisher,
    # signature (valid, none, invalid, or $null when not checked) and whether
    # it is Microsoft's. Remembered per path for the run.
    param([string]$Path)
    $facts = [ordered]@{ found = $null; publisher = $null; signature = $null; microsoft = $false }
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path -notmatch '^(?:[A-Za-z]:\\|\\\\)') { return $facts }
    $key = $Path.ToLowerInvariant()
    if ($script:StartupFileCache.ContainsKey($key)) { return $script:StartupFileCache[$key] }
    if ($Path.StartsWith('\\')) {
        # A network path is not looked at: a share that is not there holds
        # each look up for many seconds, and a signature check reads the whole
        # file over the network. Found, publisher and signature stay unknown.
        $script:StartupFileCache[$key] = $facts
        return $facts
    }
    $item = $null
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    } catch {
        # Not there at all; any other error (no access) leaves it unknown.
        if ($_.Exception -is [System.Management.Automation.ItemNotFoundException] -or [string]$_.FullyQualifiedErrorId -like 'PathNotFound*') { $facts['found'] = $false }
    }
    if ($null -ne $item -and -not $item.PSIsContainer) {
        $facts['found'] = $true
        $company = $null
        try { $company = $item.VersionInfo.CompanyName } catch { }
        $signer = $null
        # Windows' own files (Microsoft's, in the Windows folder) are not
        # checked: there are many, each check takes a moment, and only an
        # administrator can change them.
        $windowsOwn = (Test-PCDoctorStartupMicrosoft -Publisher $company) -and ((Get-PCDoctorStartupFolderKind -Path $Path) -eq 'windows')
        if (-not $windowsOwn -and $script:StartupSignatureChecks -lt $script:StartupMaxSignatureChecks) {
            $script:StartupSignatureChecks++
            try {
                $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
                switch ([string]$signature.Status) {
                    'Valid' { $facts['signature'] = 'valid' }
                    'NotSigned' { $facts['signature'] = 'none' }
                    'HashMismatch' { $facts['signature'] = 'invalid' }
                    'NotTrusted' { $facts['signature'] = 'invalid' }
                    default { $facts['signature'] = $null }
                }
                if ($facts['signature'] -eq 'valid' -and $signature.SignerCertificate) {
                    $signer = Get-PCDoctorStartupPublisherFromSubject -Subject $signature.SignerCertificate.Subject
                }
            } catch { }
        }
        $publisher = Select-PCDoctorStartupPublisher -Company $company -Signer $signer
        $facts['publisher'] = ConvertTo-PCDoctorStartupText -Text $publisher -MaxLength 64
        $facts['microsoft'] = [bool](Test-PCDoctorStartupMicrosoft -Publisher $facts['publisher'])
    }
    $script:StartupFileCache[$key] = $facts
    return $facts
}

function Resolve-PCDoctorStartupPath {
    # A bare file name ("ctfmon.exe") is looked for in System32 and the
    # Windows folder, as Windows would; a full path is returned as it is.
    param([string]$Path, [hashtable]$Folders = @{})
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ($Path -match '^[A-Za-z]:\\') {
        # As Windows does, a program named without ".exe" is looked for with it.
        try {
            if (-not [System.IO.Path]::HasExtension($Path) -and -not [System.IO.File]::Exists($Path) -and [System.IO.File]::Exists($Path + '.exe')) { return $Path + '.exe' }
        } catch { }
        return $Path
    }
    if ($Path -match '^\\\\') { return $Path }
    if ($Path -match '[\\/]') { return $Path }
    foreach ($folder in @([Environment]::SystemDirectory, $Folders['Windows'])) {
        if (-not $folder) { continue }
        $candidate = Join-Path $folder $Path
        if ([System.IO.File]::Exists($candidate)) { return $candidate }
    }
    return $Path
}

function ConvertTo-PCDoctorStartupItem {
    # One startup item for specs.json from what was read: the folder path is
    # used for the folder kind and dropped; only the file name is kept.
    param([string]$Name, [string]$Source, [string]$Scope, [string]$Path, $Enabled,
        [System.Collections.IDictionary]$Facts = @{}, [hashtable]$Folders = @{})
    $file = $null
    if ($Path) { $file = ConvertTo-PCDoctorStartupText -Text (($Path -split '[\\/]')[-1]) -MaxLength 80 }
    $enabledValue = $null
    if ($Enabled -is [bool]) { $enabledValue = $Enabled }
    $found = $null
    if ($Facts['found'] -is [bool]) { $found = $Facts['found'] }
    return [ordered]@{
        name      = ConvertTo-PCDoctorStartupText -Text $Name -MaxLength 80
        source    = $Source
        scope     = $Scope
        enabled   = $enabledValue
        file      = $file
        folder    = Get-PCDoctorStartupFolderKind -Path $Path -Folders $Folders
        found     = $found
        publisher = $Facts['publisher']
        signature = $Facts['signature']
        microsoft = [bool]$Facts['microsoft']
    }
}

function Get-PCDoctorStartupApprovedValues {
    # name -> on/off from one StartupApproved subkey (Run, Run32,
    # StartupFolder) of a hive. Empty when the key is not there.
    param([Microsoft.Win32.RegistryKey]$Hive, [string]$SubKey)
    $values = @{}
    if ($null -eq $Hive) { return $values }
    $key = $null
    try {
        $key = $Hive.OpenSubKey($script:StartupApprovedKey + '\' + $SubKey)
        if ($null -eq $key) { return $values }
        foreach ($name in $key.GetValueNames()) {
            $state = Test-PCDoctorStartupApproved -Data $key.GetValue($name)
            if ($null -ne $state) { $values[$name.ToLowerInvariant()] = $state }
        }
    } catch { } finally { if ($key) { $key.Close() } }
    return $values
}

function Get-PCDoctorStartupRegistryItems {
    # The Run and RunOnce keys of HKLM (64 and 32-bit) and HKCU.
    param([hashtable]$Folders = @{})
    $items = New-Object System.Collections.Generic.List[object]
    $machine = $null
    $user = $null
    try { $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64) } catch { }
    try { $user = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Registry64) } catch { }
    $places = @(
        @{ Hive = $machine; Key = $script:StartupRunKey; Source = 'run'; Scope = 'machine'; Approved = 'Run' },
        @{ Hive = $machine; Key = $script:StartupRun32Key; Source = 'run'; Scope = 'machine'; Approved = 'Run32' },
        @{ Hive = $machine; Key = $script:StartupRunOnceKey; Source = 'run_once'; Scope = 'machine'; Approved = $null },
        @{ Hive = $machine; Key = $script:StartupRunOnce32Key; Source = 'run_once'; Scope = 'machine'; Approved = $null },
        @{ Hive = $user; Key = $script:StartupRunKey; Source = 'run'; Scope = 'user'; Approved = 'Run' },
        @{ Hive = $user; Key = $script:StartupRunOnceKey; Source = 'run_once'; Scope = 'user'; Approved = $null }
    )
    try {
        foreach ($place in $places) {
            if ($null -eq $place.Hive) { continue }
            $approved = @{}
            if ($place.Approved) { $approved = Get-PCDoctorStartupApprovedValues -Hive $place.Hive -SubKey $place.Approved }
            $key = $null
            try {
                $key = $place.Hive.OpenSubKey($place.Key)
                if ($null -eq $key) { continue }
                foreach ($name in $key.GetValueNames()) {
                    if ([string]::IsNullOrEmpty($name)) { continue }
                    $command = [string]$key.GetValue($name, '', [Microsoft.Win32.RegistryValueOptions]::None)
                    $path = Resolve-PCDoctorStartupPath -Path (Get-PCDoctorStartupCommandFile -CommandLine $command) -Folders $Folders
                    $enabled = $true
                    if ($approved.ContainsKey($name.ToLowerInvariant())) { $enabled = $approved[$name.ToLowerInvariant()] }
                    $items.Add((ConvertTo-PCDoctorStartupItem -Name $name -Source $place.Source -Scope $place.Scope -Path $path -Enabled $enabled -Facts (Get-PCDoctorStartupFileFacts -Path $path) -Folders $Folders))
                }
            } catch { } finally { if ($key) { $key.Close() } }
        }
    } finally {
        if ($machine) { $machine.Close() }
        if ($user) { $user.Close() }
    }
    return , $items.ToArray()
}

function Get-PCDoctorStartupFolderItems {
    # The user's Startup folder and the one for all users. A shortcut's target
    # is the program; any other file is the program itself.
    param([hashtable]$Folders = @{})
    $items = New-Object System.Collections.Generic.List[object]
    $shell = $null
    try { $shell = New-Object -ComObject WScript.Shell } catch { }
    $machine = $null
    $user = $null
    try { $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64) } catch { }
    try { $user = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Registry64) } catch { }
    try {
        foreach ($place in @(@{ Folder = 'Startup'; Scope = 'user'; Hive = $user }, @{ Folder = 'CommonStartup'; Scope = 'machine'; Hive = $machine })) {
            $folder = $null
            try { $folder = [Environment]::GetFolderPath($place.Folder) } catch { }
            if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
            $approved = Get-PCDoctorStartupApprovedValues -Hive $place.Hive -SubKey 'StartupFolder'
            foreach ($file in @(Get-ChildItem -LiteralPath $folder -File -Force -ErrorAction SilentlyContinue)) {
                if ($file.Name -ieq 'desktop.ini') { continue }
                $path = $file.FullName
                if ($file.Extension -ieq '.lnk') {
                    $path = $null
                    if ($shell) {
                        try {
                            $target = [string]$shell.CreateShortcut($file.FullName).TargetPath
                            if ($target) { $path = $target }
                        } catch { }
                    }
                }
                $enabled = $true
                if ($approved.ContainsKey($file.Name.ToLowerInvariant())) { $enabled = $approved[$file.Name.ToLowerInvariant()] }
                $items.Add((ConvertTo-PCDoctorStartupItem -Name $file.BaseName -Source 'startup_folder' -Scope $place.Scope -Path $path -Enabled $enabled -Facts (Get-PCDoctorStartupFileFacts -Path $path) -Folders $Folders))
            }
        }
    } finally {
        if ($machine) { $machine.Close() }
        if ($user) { $user.Close() }
        if ($shell) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) } catch { } }
    }
    return , $items.ToArray()
}

function Test-PCDoctorStartupTaskTrigger {
    # Does a scheduled task run at sign-in or at start-up? Only triggers that
    # are on count.
    param([object[]]$Triggers)
    foreach ($trigger in @($Triggers)) {
        if ($null -eq $trigger) { continue }
        if ($trigger.PSObject.Properties['Enabled'] -and $trigger.Enabled -eq $false) { continue }
        $class = $null
        try { $class = [string]$trigger.CimClass.CimClassName } catch { }
        if (-not $class -and $trigger.PSObject.Properties['CimClassName']) { $class = [string]$trigger.CimClassName }
        if ($class -in @('MSFT_TaskLogonTrigger', 'MSFT_TaskBootTrigger')) { return $true }
    }
    return $false
}

function Get-PCDoctorStartupTaskItems {
    # Scheduled tasks outside \Microsoft\ that run at sign-in or start-up.
    param([hashtable]$Folders = @{})
    $items = New-Object System.Collections.Generic.List[object]
    $tasks = @()
    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop) } catch { return , $items.ToArray() }
    foreach ($task in $tasks) {
        if ($null -eq $task) { continue }
        if ([string]$task.TaskPath -like '\Microsoft\*') { continue }
        if (-not (Test-PCDoctorStartupTaskTrigger -Triggers @($task.Triggers))) { continue }
        $action = $null
        foreach ($candidate in @($task.Actions)) {
            if ($candidate -and $candidate.PSObject.Properties['Execute'] -and $candidate.Execute) { $action = $candidate; break }
        }
        if ($null -eq $action) { continue }
        $execute = ([string]$action.Execute).Trim()
        if (-not $execute.StartsWith('"') -and $execute.Contains(' ')) { $execute = '"' + $execute + '"' }
        $command = $execute
        if ($action.Arguments) { $command += ' ' + [string]$action.Arguments }
        $path = Resolve-PCDoctorStartupPath -Path (Get-PCDoctorStartupCommandFile -CommandLine $command) -Folders $Folders
        $enabled = ([string]$task.State -ne 'Disabled')
        $items.Add((ConvertTo-PCDoctorStartupItem -Name ([string]$task.TaskName) -Source 'task' -Scope 'machine' -Path $path -Enabled $enabled -Facts (Get-PCDoctorStartupFileFacts -Path $path) -Folders $Folders))
    }
    return , $items.ToArray()
}

function Get-PCDoctorStartupServiceItems {
    # Running services set to Automatic, other than Windows' and Microsoft's:
    # svchost-hosted services are Windows', and a program whose publisher is
    # Microsoft is left out.
    param([hashtable]$Folders = @{})
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($service in @(Get-PCDoctorCim -ClassName 'Win32_Service' -Filter "StartMode = 'Auto' AND State = 'Running'")) {
        if ($null -eq $service) { continue }
        $path = Resolve-PCDoctorStartupPath -Path (Get-PCDoctorStartupCommandFile -CommandLine ([string]$service.PathName)) -Folders $Folders
        if (-not $path) { continue }
        if ((($path -split '[\\/]')[-1]) -ieq 'svchost.exe') { continue }
        $facts = Get-PCDoctorStartupFileFacts -Path $path
        if ($facts['microsoft']) { continue }
        $name = [string]$service.DisplayName
        if (-not $name) { $name = [string]$service.Name }
        $items.Add((ConvertTo-PCDoctorStartupItem -Name $name -Source 'service' -Scope 'machine' -Path $path -Enabled $true -Facts $facts -Folders $Folders))
    }
    return , $items.ToArray()
}

function Get-PCDoctorProcessSample {
    # One reading of every process: id, name, CPU seconds so far (or $null when
    # Windows does not say, for a protected process) and memory in use.
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($process in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($null -eq $process) { continue }
        $cpu = $null
        try { $cpu = [double]$process.TotalProcessorTime.TotalSeconds } catch { }
        $memory = [int64]0
        try { $memory = [int64]$process.WorkingSet64 } catch { }
        $list.Add([pscustomobject]@{ Id = [int]$process.Id; Name = [string]$process.ProcessName; CpuSeconds = $cpu; WorkingSetBytes = $memory })
    }
    return , $list.ToArray()
}

function Measure-PCDoctorBusyProcesses {
    # The busiest programs from two readings $Seconds apart: per program name,
    # how many copies run, the share of the whole CPU they used between the
    # readings and the memory they hold at the second. The top $Top by CPU
    # and the top $Top by memory, busiest first. Process 0 (Idle) and the ids
    # in $ExcludeIds (PC Doctor itself) are left out.
    param([object[]]$Before, [object[]]$After, [double]$Seconds = 1.0, [int]$Processors = 1,
        [int[]]$ExcludeIds = @(), [int]$Top = 10)
    if ($Seconds -le 0) { $Seconds = 1.0 }
    if ($Processors -lt 1) { $Processors = 1 }
    $earlier = @{}
    foreach ($process in @($Before)) {
        if ($null -ne $process -and $null -ne $process.CpuSeconds) { $earlier[[int]$process.Id] = $process }
    }
    $groups = @{}
    $order = New-Object System.Collections.Generic.List[string]
    $count = 0
    foreach ($process in @($After)) {
        if ($null -eq $process) { continue }
        $id = [int]$process.Id
        if ($id -eq 0 -or $ExcludeIds -contains $id) { continue }
        $count++
        $name = [string]$process.Name
        if (-not $name) { continue }
        $key = $name.ToLowerInvariant()
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = [ordered]@{ name = $name; instances = 0; cpu = 0.0; cpu_known = $false; memory = [int64]0 }
            $order.Add($key)
        }
        $group = $groups[$key]
        $group['instances'] = [int]$group['instances'] + 1
        $group['memory'] = [int64]$group['memory'] + [int64]$process.WorkingSetBytes
        if ($null -ne $process.CpuSeconds -and $earlier.ContainsKey($id) -and [string]$earlier[$id].Name -ieq $name) {
            $delta = [double]$process.CpuSeconds - [double]$earlier[$id].CpuSeconds
            if ($delta -lt 0.0) { $delta = 0.0 }
            $group['cpu'] = [double]$group['cpu'] + $delta
            $group['cpu_known'] = $true
        }
    }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($key in $order) {
        $group = $groups[$key]
        $cpuPct = $null
        if ($group['cpu_known']) {
            $cpuPct = [Math]::Round([Math]::Min(100.0, [double]$group['cpu'] / $Seconds / $Processors * 100.0), 1)
        }
        $rows.Add([ordered]@{
            name      = ConvertTo-PCDoctorStartupText -Text $group['name'] -MaxLength 64
            instances = [int]$group['instances']
            cpu_pct   = $cpuPct
            memory_mb = [int64][Math]::Round([double]$group['memory'] / 1MB)
        })
    }
    $all = $rows.ToArray()
    $byCpu = @($all | Where-Object { $null -ne $_['cpu_pct'] } | Sort-Object -Property @{ Expression = { [double]$_['cpu_pct'] }; Descending = $true }, @{ Expression = { [int64]$_['memory_mb'] }; Descending = $true } | Select-Object -First $Top)
    $byMemory = @($all | Sort-Object -Property @{ Expression = { [int64]$_['memory_mb'] }; Descending = $true } | Select-Object -First $Top)
    $kept = New-Object System.Collections.Generic.List[object]
    foreach ($row in ($byCpu + $byMemory)) {
        if ($null -eq $row['name']) { continue }
        if ($kept.Contains($row)) { continue }
        $kept.Add($row)
    }
    $sorted = @($kept.ToArray() | Sort-Object -Property @{ Expression = { if ($null -eq $_['cpu_pct']) { -1.0 } else { [double]$_['cpu_pct'] } }; Descending = $true }, @{ Expression = { [int64]$_['memory_mb'] }; Descending = $true })
    return [ordered]@{
        sample_seconds     = [Math]::Round($Seconds, 2)
        logical_processors = $Processors
        process_count      = $count
        top                = $sorted
    }
}

function Get-PCDoctorBackgroundLoad {
    # Two readings of every process a second apart, PC Doctor's own left out.
    $processors = [Environment]::ProcessorCount
    $before = Get-PCDoctorProcessSample
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds $script:StartupSampleMilliseconds
    $after = Get-PCDoctorProcessSample
    $clock.Stop()
    return (Measure-PCDoctorBusyProcesses -Before $before -After $after -Seconds $clock.Elapsed.TotalSeconds -Processors $processors -ExcludeIds @($PID) -Top $script:StartupTopProcesses)
}

function Get-PCDoctorStartup {
    # The specs.json "startup" object: what starts with Windows, and the
    # busiest programs at the time of the check. A part that cannot be read
    # is left empty and named in "error"; the run goes on.
    $script:StartupFileCache = @{}
    $script:StartupSignatureChecks = 0
    $problems = New-Object System.Collections.Generic.List[string]
    $result = [ordered]@{
        source      = 'registry, startup folders, scheduled tasks, services'
        error       = $null
        items_total = 0
        truncated   = $false
        items       = @()
        processes   = $null
    }
    # The processes first, before PC Doctor's own reading of the registry and
    # files adds to the load.
    try { $result['processes'] = Get-PCDoctorBackgroundLoad } catch { $problems.Add('the running programs could not be read') }
    $folders = Get-PCDoctorStartupFolders
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($part in @('the Run keys', 'the Startup folders', 'the scheduled tasks', 'the services')) {
        try {
            $found = switch ($part) {
                'the Run keys' { Get-PCDoctorStartupRegistryItems -Folders $folders }
                'the Startup folders' { Get-PCDoctorStartupFolderItems -Folders $folders }
                'the scheduled tasks' { Get-PCDoctorStartupTaskItems -Folders $folders }
                default { Get-PCDoctorStartupServiceItems -Folders $folders }
            }
            foreach ($item in @($found)) { if ($null -ne $item) { $all.Add($item) } }
        } catch { $problems.Add($part + ' could not be read') }
    }
    $result['items_total'] = $all.Count
    if ($all.Count -gt $script:StartupMaxItems) {
        $result['truncated'] = $true
        $kept = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $script:StartupMaxItems; $i++) { $kept.Add($all[$i]) }
        $result['items'] = $kept.ToArray()
    } else {
        $result['items'] = $all.ToArray()
    }
    if ($problems.Count -gt 0) { $result['error'] = ($problems -join '; ') }
    return $result
}

Export-ModuleMember -Function *-PCDoctor*
