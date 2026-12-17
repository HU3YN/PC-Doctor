# Pester 5 tests for the collector's functions. Run on Windows:
#   Invoke-Pester collector/tests
# They need no admin rights, no PresentMon and no LibreHardwareMonitor.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking

    function New-Sensor([string]$Id, [string]$Type, [string]$Text, $Value) {
        [pscustomobject]@{ SensorId = $Id; Type = $Type; Text = $Text; Value = $Value }
    }
}

Describe 'PCDoctor.cmd opened on its own' {
    It 'says to unzip first and stops, before asking for administrator rights' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        # As when it is double-clicked inside the zip: Windows copies only this
        # file to a temp folder (convenience, 2026-12-09).
        $alone = Join-Path $TestDrive 'alone'
        $null = New-Item -ItemType Directory -Path $alone
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\PCDoctor.cmd') -Destination $alone
        $cmd = Join-Path $alone 'PCDoctor.cmd'
        $output = cmd.exe /d /c "`"$cmd`" < nul" 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'Extract All'
        $output | Should -Not -Match 'administrator rights'
    }

    It 'tells a network path from a local one before asking for administrator rights' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        # The administrator window cannot see a mapped drive, so from one the
        # collector runs without elevating. The check is the PowerShell line in
        # PCDoctor.cmd, run here as cmd.exe runs it.
        $line = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\PCDoctor.cmd') |
            Where-Object { $_ -match "DriveType -eq 'Network'" } | Select-Object -First 1
        $line | Should -Not -BeNullOrEmpty
        $command = [regex]::Match($line, '-Command "(.*)"\s*$').Groups[1].Value
        $command | Should -Not -BeNullOrEmpty
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $results = foreach ($path in @('C:\PC Doctor\PCDoctor.cmd', '\\server\share\PC Doctor\PCDoctor.cmd')) {
            $env:PCDOCTOR_SELF = $path
            & $powershell -NoProfile -Command $command
            $LASTEXITCODE
        }
        Remove-Item Env:\PCDOCTOR_SELF
        ($results -join ',') | Should -Be '0,3'
    }
}

Describe 'Sending the result back and opening it' {
    It 'reads the dashboard address from send-to.txt, and nothing else' {
        $folder = Join-Path $TestDrive 'send'
        $null = New-Item -ItemType Directory -Path $folder
        Get-PCDoctorSendTo -Folder $folder | Should -BeNullOrEmpty
        Set-Content -LiteralPath (Join-Path $folder 'send-to.txt') -Value @('', '  http://192.168.1.20:8080/  ')
        Get-PCDoctorSendTo -Folder $folder | Should -Be 'http://192.168.1.20:8080'
        # Also a look-alike letter (the Kelvin sign, U+212A, written as a
        # number to keep this file ASCII) and an upper-case scheme.
        $kelvin = 'http://' + [char]0x212A + 'ey.example'
        foreach ($bad in @('file:///C:/x', 'http://host/path', 'http://user@host', 'javascript:alert(1)', 'http://a b', $kelvin, 'HTTP://HOST')) {
            Set-Content -LiteralPath (Join-Path $folder 'send-to.txt') -Value $bad -Encoding UTF8
            Get-PCDoctorSendTo -Folder $folder | Should -BeNullOrEmpty -Because $bad
        }
    }

    It 'writes the link only to a pcdoctor-link file in the temp folder' {
        $good = Join-Path ([System.IO.Path]::GetTempPath()) ('pcdoctor-link-' + [guid]::NewGuid().ToString('N') + '.txt')
        Test-PCDoctorResultLinkFile -Path $good | Should -BeTrue
        Test-PCDoctorResultLinkFile -Path (Join-Path $TestDrive 'pcdoctor-link-0123456789abcdef0123456789abcdef.txt') | Should -BeFalse
        Test-PCDoctorResultLinkFile -Path (Join-Path ([System.IO.Path]::GetTempPath()) 'other.txt') | Should -BeFalse
        Test-PCDoctorResultLinkFile -Path (Join-Path ([System.IO.Path]::GetTempPath()) 'x\..\..\pcdoctor-link-0123456789abcdef0123456789abcdef.txt') | Should -BeFalse
        $link = 'http://192.168.1.20:8080/r/AbCdEfGhIjKlMnOpQrSt_-12'
        try {
            Write-PCDoctorResultLink -Path $good -Link $link | Should -BeTrue
            Read-PCDoctorHandedLink -Path $good | Should -Be $link
            Write-PCDoctorResultLink -Path $good -Link 'http://evil.example/download.exe' | Should -BeFalse
            Read-PCDoctorHandedLink -Path $good | Should -Be $link
            # Something already where the side file goes (a planted file or
            # link): refused, and left as it was.
            Set-Content -LiteralPath "$good.partial" -Value 'planted'
            Write-PCDoctorResultLink -Path $good -Link $link | Should -BeFalse
            (Get-Content -LiteralPath "$good.partial" -Raw).Trim() | Should -Be 'planted'
        } finally {
            Remove-Item -LiteralPath $good, "$good.partial" -Force -ErrorAction SilentlyContinue
        }
    }

    It 'accepts only a result link' {
        Read-PCDoctorHandedLink -Text 'http://pc:8080/runs/0123456789abcdef0123456789abcdef' | Should -Not -BeNullOrEmpty
        foreach ($bad in @('http://pc:8080/r/short', 'file:///C:/Windows', 'http://pc/r/AbCdEfGhIjKlMnOpQrSt?x=1', 'cmd.exe /c calc')) {
            Read-PCDoctorHandedLink -Text $bad | Should -BeNullOrEmpty -Because $bad
        }
    }

    It 'elevates, waits for the link and opens it from the window that is not elevated' {
        Mock -ModuleName PCDoctorCollector Start-Process -ParameterFilter { $Verb -eq 'RunAs' } {
            # The administrator window: hand a link back through the file it was given.
            $path = [regex]::Match($ArgumentList, '-ResultLinkFile "([^"]+)"').Groups[1].Value
            [System.IO.File]::WriteAllText($path, 'http://pc:8080/r/AbCdEfGhIjKlMnOpQrSt_-12')
            [pscustomobject]@{ HasExited = $false }
        }
        Mock -ModuleName PCDoctorCollector Start-Process -ParameterFilter { $Verb -ne 'RunAs' } { }
        Mock -ModuleName PCDoctorCollector Write-Host { }
        Start-PCDoctorElevated -Self 'C:\PCDoctor.cmd' -Arguments '-Mode Quick' -PollMilliseconds 10 | Should -Be 0
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 1 -Exactly -ParameterFilter {
            $Verb -eq 'RunAs' -and $ArgumentList -match '^-Mode Quick -ResultLinkFile "'
        }
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'http://pc:8080/r/AbCdEfGhIjKlMnOpQrSt_-12?sent=1'
        }
        @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'pcdoctor-link-*.txt').Count | Should -Be 0
    }

    It 'does not wait when a program started it (-NonInteractive)' {
        Mock -ModuleName PCDoctorCollector Start-Process { }
        Mock -ModuleName PCDoctorCollector Write-Host { }
        Start-PCDoctorElevated -Self 'C:\PCDoctor.cmd' -Arguments '-Mode Quick -NonInteractive' | Should -Be 0
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 1 -Exactly -ParameterFilter {
            $Verb -eq 'RunAs' -and $ArgumentList -eq '-Mode Quick -NonInteractive'
        }
        Should -Invoke -ModuleName PCDoctorCollector Write-Host -Times 0 -Exactly
        foreach ($short in @('-noni', '-Non', '-NONINTER', '-NonInteractive:$true')) {
            Start-PCDoctorElevated -Self 'C:\PCDoctor.cmd' -Arguments "-Mode Quick $short" | Should -Be 0
        }
        Should -Invoke -ModuleName PCDoctorCollector Write-Host -Times 0 -Exactly
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 0 -Exactly -ParameterFilter { $ArgumentList -match 'ResultLinkFile' }
    }

    It 'stops waiting when the administrator window closes, and says no when Windows refuses' {
        Mock -ModuleName PCDoctorCollector Start-Process -ParameterFilter { $Verb -eq 'RunAs' } { [pscustomobject]@{ HasExited = $true } }
        Mock -ModuleName PCDoctorCollector Start-Process -ParameterFilter { $Verb -ne 'RunAs' } { }
        Mock -ModuleName PCDoctorCollector Write-Host { }
        Start-PCDoctorElevated -Self 'C:\PCDoctor.cmd' -Arguments '' -PollMilliseconds 10 | Should -Be 0
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 0 -Exactly -ParameterFilter { $Verb -ne 'RunAs' }
        Mock -ModuleName PCDoctorCollector Start-Process -ParameterFilter { $Verb -eq 'RunAs' } { throw 'The operation was canceled by the user.' }
        Start-PCDoctorElevated -Self 'C:\PCDoctor.cmd' -Arguments '' -PollMilliseconds 10 | Should -Be 1
    }
}

Describe 'Get-PCDoctorRevealArguments' {
    It 'selects the file, quoted, so a path with spaces works' {
        Get-PCDoctorRevealArguments -Path 'C:\Users\Me\PC Doctor\runs\PCDoctor-run-1.zip' |
            Should -Be '/select,"C:\Users\Me\PC Doctor\runs\PCDoctor-run-1.zip"'
    }
    It 'gives nothing for an empty or relative path or one with a quote' {
        Get-PCDoctorRevealArguments -Path '' | Should -BeNullOrEmpty
        Get-PCDoctorRevealArguments -Path 'runs\x.zip' | Should -BeNullOrEmpty
        Get-PCDoctorRevealArguments -Path 'C:\a"b.zip' | Should -BeNullOrEmpty
    }
}

Describe 'Add-PCDoctorType' {
    It 'compiles the type and leaves TMP and TEMP as they were' {
        # On GitHub's Windows runner this runs elevated on Windows PowerShell
        # 5.1, where the compile goes through an admin-only folder.
        $tmp = $env:TMP
        $temp = $env:TEMP
        $name = 'PCDoctorAddTypeTest' + [guid]::NewGuid().ToString('N')
        Add-PCDoctorType -Source ('public static class ' + $name + ' { public static int Answer() { return 42; } }')
        ($name -as [type])::Answer() | Should -Be 42
        $env:TMP | Should -Be $tmp
        $env:TEMP | Should -Be $temp
    }
    It 'relies on Add-Type compiling through TMP on Windows PowerShell 5.1' -Skip:($PSVersionTable.PSEdition -eq 'Core') {
        # The fix moves the compile by moving TMP and TEMP. This shows 5.1's
        # Add-Type really goes through them: pointed at a folder that does not
        # exist, the compile fails (security review, 2026-12-09).
        $tmp = $env:TMP
        $temp = $env:TEMP
        $missing = Join-Path $env:SystemDrive ('pcdoctor-no-such-folder-' + [guid]::NewGuid().ToString('N'))
        $name = 'PCDoctorTmpProbe' + [guid]::NewGuid().ToString('N')
        try {
            $env:TMP = $missing
            $env:TEMP = $missing
            { Add-Type -TypeDefinition ('public static class ' + $name + ' { }') -ErrorAction Stop } | Should -Throw
        } finally {
            $env:TMP = $tmp
            $env:TEMP = $temp
        }
        ($name -as [type]) | Should -BeNullOrEmpty
    }
    It 'puts TMP and TEMP back when the compile fails' {
        $tmp = $env:TMP
        { Add-PCDoctorType -Source 'this is not C#' } | Should -Throw
        $env:TMP | Should -Be $tmp
    }
}

Describe 'Protect-PCDoctorText' {
    It 'removes user folders, serial numbers and the computer name' {
        $text = "Dump at C:\Users\Alice\AppData\x.dmp, device serial number: ABC123XYZ on $env:COMPUTERNAME"
        $clean = Protect-PCDoctorText -Text $text
        $clean | Should -Not -Match 'Alice'
        $clean | Should -Not -Match 'ABC123XYZ'
        $clean | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME))
        $clean | Should -Match '^Dump at <path>, device serial number: <removed> on '
    }
    It 'caps the length and survives empty input' {
        (Protect-PCDoctorText -Text ('x' * 5000)).Length | Should -Be 600
        Protect-PCDoctorText -Text $null | Should -Be ''
    }
    It 'leaves hardware text alone' {
        $text = 'A fatal hardware error has occurred. Reported by component: Processor Core'
        Protect-PCDoctorText -Text $text | Should -Be $text
    }
    It 'removes the name from the old Documents and Settings folder too' {
        # Security audit, 2026-12-10.
        $clean = Protect-PCDoctorText -Text 'C:\Documents and Settings\Bob Jones\Desktop\x.exe'
        $clean | Should -Be '<path>'
    }
    It 'removes a file name Ntfs gives without a drive letter' {
        # Ntfs event 55 names the damaged file relative to its volume (review
        # 2026-12-15); the volume and the rest of the message stay.
        $text = "A corruption was discovered in the file system structure on volume C:.`r`n`r`nThe Master File Table (MFT) contains a corrupted file record.  The file reference number is 0x1000000001234.  The name of the file is `"\Users\John\Documents\Tax 2025.pdf`"."
        $clean = Protect-PCDoctorText -Text $text
        $clean | Should -Not -Match 'John|Documents|Tax|2025|pdf'
        $clean | Should -Match 'on volume C:\.'
        $clean | Should -Match 'The name of the file is "<path>"\.$'
        $clean | Should -Match 'reference number is 0x1000000001234\.'
    }
    It 'removes device, UNC and long paths, quoted or not' {
        $volume = 'The file system structure on the disk is corrupt and unusable. Please run the chkdsk utility on the volume \Device\HarddiskVolume3.'
        Protect-PCDoctorText -Text $volume | Should -Be $volume
        $samples = @(
            'The name of the file is \Device\HarddiskVolume3\Users\John Smith\Documents\Tax 2025.pdf and more',
            'The name of the file is "\Device\HarddiskVolume3\Users\John Smith\Documents\Tax 2025.pdf".',
            'Could not open \\fileserver\share\John\notes.txt today',
            'Could not open \\?\C:\Users\John\notes.txt today',
            'Could not open D:\Projects\John\notes.txt today',
            'Could not open C:/Users/John/notes.txt today'
        )
        foreach ($sample in $samples) {
            $clean = Protect-PCDoctorText -Text $sample
            $clean | Should -Not -Match 'John|notes|Tax|Users|Projects|fileserver'
            $clean | Should -Match '<path>'
        }
        Protect-PCDoctorText -Text $samples[0] | Should -Be 'The name of the file is <path> and more'
        Protect-PCDoctorText -Text $samples[2] | Should -Be 'Could not open <path> today'
    }
    It 'keeps the disk names the diagnosis reads from disk events' {
        # The analyzer finds the disk number in "\Device\Harddisk1\DR1" (ids 7,
        # 51, 52, 11) and in "Disk 1" (id 153).
        $messages = @(
            'The device, \Device\Harddisk1\DR1, has a bad block.',
            'An error was detected on device \Device\Harddisk2\DR2 during a paging operation.',
            'The driver has detected that device \Device\Harddisk0\DR0 has predicted that it will fail. Immediately back up your data and replace your hard disk drive. A failure may be imminent.',
            'The IO operation at logical block address 0x2a8f30 for Disk 1 (PDO name: \Device\0000002f) was retried.',
            'Reset to device, \Device\RaidPort0, was issued.',
            'The driver detected a controller error on \Device\Harddisk3\DR3.'
        )
        foreach ($message in $messages) { Protect-PCDoctorText -Text $message | Should -Be $message }
        Protect-PCDoctorText -Text '\Device\Harddisk1\DR1' -MaxLength 200 | Should -Be '\Device\Harddisk1\DR1'
    }
    It 'keeps driver paths in System32 but not a path joined to them' {
        Protect-PCDoctorText -Text '\SystemRoot\System32\drivers\nvlddmkm.sys' | Should -Be '\SystemRoot\System32\drivers\nvlddmkm.sys'
        Protect-PCDoctorText -Text 'C:\Windows\System32\x.dll;C:\Users\John\y.txt' | Should -Be '<path>'
        Protect-PCDoctorText -Text 'C:\Windows\System32\..\..\Users\John\y.txt' | Should -Be '<path>'
    }
    It 'leaves text with colons and web addresses alone' {
        $text = 'Bus:Device:Function: 0x0:0x1:0x0, see https://example.com/a/b'
        Protect-PCDoctorText -Text $text | Should -Be $text
    }
}

Describe 'Event messages' {
    It 'keep no file names from an Ntfs 55 record' {
        $record = [pscustomobject]@{
            TimeCreated  = [datetime]'2026-12-01T10:00:00Z'
            ProviderName = 'Ntfs'
            Id           = 55
            Level        = 2
            LogName      = 'System'
            Message      = 'A corruption was discovered in the file system structure on volume C:. The name of the file is "\Users\John\Documents\Tax 2025.pdf".'
        }
        $record | Add-Member -MemberType ScriptMethod -Name ToXml -Value { '<Event><EventData><Data Name="DriveName">C:</Data></EventData></Event>' }
        $converted = ConvertTo-PCDoctorEvent $record
        $converted.message | Should -Be 'A corruption was discovered in the file system structure on volume C:. The name of the file is "<path>".'
        $converted.id | Should -Be 55
    }
    It 'keep the disk path of a disk 7 record' {
        $record = [pscustomobject]@{
            TimeCreated  = [datetime]'2026-12-01T10:00:00Z'
            ProviderName = 'disk'
            Id           = 7
            Level        = 2
            LogName      = 'System'
            Message      = 'The device, \Device\Harddisk1\DR1, has a bad block.'
        }
        $record | Add-Member -MemberType ScriptMethod -Name ToXml -Value { '<Event><EventData><Data Name="param1">\Device\Harddisk1\DR1</Data></EventData></Event>' }
        $converted = ConvertTo-PCDoctorEvent $record
        $converted.message | Should -Be 'The device, \Device\Harddisk1\DR1, has a bad block.'
        $converted.data['param1'] | Should -Be '\Device\Harddisk1\DR1'
    }
}

Describe 'Text from a server' {
    It 'is printed without control characters or direction overrides' {
        $esc = [char]27
        $text = "Healthy$esc]0;owned$([char]7) ok$esc[2J`r`nnext $([char]0x202E)txt.exe"
        $clean = ConvertTo-PCDoctorPrintable -Text $text
        $clean | Should -Not -Match '[\p{Cc}\u202E]'
        $clean | Should -Match '^Healthy'
        (ConvertTo-PCDoctorPrintable -Text ('x' * 1000)).Length | Should -Be 300
        ConvertTo-PCDoctorPrintable -Text $null | Should -Be ''
    }
}

Describe 'Programs started as administrator' {
    It 'get a PATH of Windows and Program Files folders only' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        # A DLL in a user-writable PATH folder would load into an elevated
        # program that looks for one it does not ship (audit, 2026-12-10).
        $windows = [Environment]::GetFolderPath('Windows')
        $programFiles = [Environment]::GetFolderPath('ProgramFiles')
        $machine = @(
            'C:\Users\someone\bin', '%SystemRoot%\system32', "$programFiles\Git\cmd", 'D:\tools',
            "$windows\Temp\drop", "$windows\..\Users\x", 'relative\dir', '"' + "$programFiles\Quoted" + '"', ''
        ) -join ';'
        $parts = @((Get-PCDoctorSafePath -MachinePath $machine) -split ';')
        $parts[0] | Should -Be ([Environment]::SystemDirectory)
        $parts | Should -Contain "$programFiles\Git\cmd"
        $parts | Should -Contain "$programFiles\Quoted"
        $parts | Should -Not -Contain 'C:\Users\someone\bin'
        $parts | Should -Not -Contain 'D:\tools'
        $parts | Should -Not -Contain "$windows\Temp\drop"
        ($parts | Where-Object { $_ -match '\.\.|relative' }) | Should -BeNullOrEmpty
    }
    It 'run Windows tools from System32, not the folder the collector started in' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        Push-Location -LiteralPath $TestDrive
        try {
            $folder = (Invoke-PCDoctorSystemTool -Name 'cmd.exe' -ArgumentList '/d', '/c', 'cd') | Select-Object -First 1
            $folder | Should -Be ([Environment]::SystemDirectory)
            (Get-Location).Path | Should -Be (Get-Item -LiteralPath $TestDrive).FullName
        } finally { Pop-Location }
        Invoke-PCDoctorSystemTool -Name 'no-such-tool.exe' | Should -BeNullOrEmpty
    }
}

Describe 'Select-PCDoctorDrawingProcess' {
    BeforeAll {
        $script:names = { param($ProcessId) @{ 46056 = 'GTA5.exe'; 100 = 'dwm.exe'; 200 = 'Other.exe' }[[int]$ProcessId] }
        function script:Engine($n, $p) { [pscustomobject]@{ Name = $n; UtilizationPercentage = $p } }
    }
    It 'reads the pid from the instance name and names the program' {
        $r = Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_46056_luid_0x00000000_0x0000D1A5_phys_0_eng_0_engtype_3D' 9) -ProcessNameOf $script:names
        $r.name | Should -Be 'GTA5.exe'
        $r.pct | Should -Be 9
    }
    It 'leaves out Windows shell processes' {
        Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_100_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 40) -ProcessNameOf $script:names | Should -BeNullOrEmpty
    }
    It 'leaves out the console window PC Doctor itself runs in' {
        foreach ($console in @('WindowsTerminal.exe', 'conhost.exe', 'OpenConsole.exe', 'powershell.exe', 'pwsh.exe', 'cmd.exe')) {
            $nameOf = [scriptblock]::Create("param(`$ProcessId) '$console'")
            Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_300_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 5) -ProcessNameOf $nameOf | Should -BeNullOrEmpty
        }
    }
    It 'ignores programs under 1% and keeps those at 1%' {
        Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 0.9) -ProcessNameOf $script:names | Should -BeNullOrEmpty
        (Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 1) -ProcessNameOf $script:names).name | Should -Be 'Other.exe'
    }
    It 'sums the engines of one process and picks the busiest' {
        $engines = @(
            (Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 0.6),
            (Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_1_engtype_3D' 0.6),
            (Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 1.1),
            (Engine 'pid_100_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 50))
        $r = Select-PCDoctorDrawingProcess -Engines $engines -ProcessNameOf $script:names
        $r.name | Should -Be 'GTA5.exe'
        $r.pct | Should -Be 1.2
    }
    It 'gives nothing when there are no counters' {
        Select-PCDoctorDrawingProcess -Engines @() -ProcessNameOf $script:names | Should -BeNullOrEmpty
        Select-PCDoctorDrawingProcess -Engines $null -ProcessNameOf $script:names | Should -BeNullOrEmpty
    }
    It 'leaves out game launchers and overlays' {
        # 2026-12-07: SocialClubHelper.exe out-drew GTA V while it loaded.
        foreach ($launcher in @('SocialClubHelper.exe', 'steamwebhelper.exe', 'EpicGamesLauncher.exe', 'Discord.exe')) {
            $nameOf = [scriptblock]::Create("param(`$ProcessId) '$launcher'")
            Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_300_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 11) -ProcessNameOf $nameOf | Should -BeNullOrEmpty
        }
    }
    It 'prefers the program in front, even when another draws more' {
        $engines = @(
            (Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 3),
            (Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 20))
        $r = Select-PCDoctorDrawingProcess -Engines $engines -ProcessNameOf $script:names -ForegroundId 46056
        $r.name | Should -Be 'GTA5.exe'
        $r.in_front | Should -BeTrue
    }
    It 'says the busiest is not in front when the console or nothing is' {
        $r = Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 9) -ProcessNameOf $script:names -ForegroundId 999
        $r.name | Should -Be 'GTA5.exe'
        $r.in_front | Should -BeFalse
        $null -eq $r.in_front | Should -BeFalse
        (Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 9) -ProcessNameOf $script:names -ForegroundId 0).in_front | Should -BeFalse
    }
    It 'does not call a shell process in front the game' {
        $engines = @(
            (Engine 'pid_100_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 30),
            (Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 5))
        $r = Select-PCDoctorDrawingProcess -Engines $engines -ProcessNameOf $script:names -ForegroundId 100
        $r.name | Should -Be 'Other.exe'
        $r.in_front | Should -BeFalse
    }
    It 'treats no window in front (id 0) as not known' {
        # Code review, 2026-12-08: a locked PC or a session with no desktop.
        $r = Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 9) -ProcessNameOf $script:names -ForegroundId 0
        $null -eq $r.in_front | Should -BeTrue
    }
    It 'counts a drawing process with the same name as the window in front' {
        # A browser game: chrome.exe's GPU process draws, another chrome.exe owns the window.
        $nameOf = { param($ProcessId) @{ 501 = 'chrome.exe'; 502 = 'chrome.exe'; 200 = 'Other.exe' }[[int]$ProcessId] }
        $engines = @(
            (Engine 'pid_502_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 4),
            (Engine 'pid_200_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 20))
        $r = Select-PCDoctorDrawingProcess -Engines $engines -ProcessNameOf $nameOf -ForegroundId 501 -ForegroundName 'chrome.exe'
        $r.name | Should -Be 'chrome.exe'
        $r.in_front | Should -BeTrue
    }
    It 'leaves in_front unknown when the foreground window was not read' {
        $r = Select-PCDoctorDrawingProcess -Engines @(Engine 'pid_46056_luid_0x0_0x1_phys_0_eng_0_engtype_3D' 9) -ProcessNameOf $script:names
        $null -eq $r.in_front | Should -BeTrue
    }
}

Describe 'Test-PCDoctorNeverTheGame' {
    It 'covers the shell, the console and launchers, in any case' {
        Test-PCDoctorNeverTheGame -Name 'DWM.exe' | Should -BeTrue
        Test-PCDoctorNeverTheGame -Name 'WindowsTerminal.exe' | Should -BeTrue
        Test-PCDoctorNeverTheGame -Name 'SocialClubHelper.exe' | Should -BeTrue
        Test-PCDoctorNeverTheGame -Name 'GTA5.exe' | Should -BeFalse
        Test-PCDoctorNeverTheGame -Name '' | Should -BeFalse
    }
}

Describe 'Test-PCDoctorUnderLoad with a drawing program' {
    It 'is busy at low load when a game is drawing' {
        $d = @{ name = 'GTA5.exe'; pct = 9 }
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 5; cpu_load_pct = 10 }, @{ gpu_load_pct = 4; cpu_load_pct = 12 }, @{ gpu_load_pct = 9; cpu_load_pct = 8 }) -DrawingProcesses @($d, $d, $null)
        $v.busy | Should -BeTrue
        $v.drawing_process | Should -Be 'GTA5.exe'
        $v.drawing_3d_pct | Should -Be 9
        # Never the program's name in text (review, 2026-11-30); the record keeps
        # it only if it turns out to be the captured game.
        Format-PCDoctorLoad $v | Should -Be 'a program drawing, GPU 5%, CPU 10%'
        $v.drawing_process | Should -Be 'GTA5.exe'
    }
    It 'waits while the program drawing is not in front' {
        # 2026-12-07 20:48: GTA V loading behind the console window.
        $behind = @{ name = 'GTA5.exe'; pct = 6; in_front = $false }
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 45 }, @{ gpu_load_pct = 50 }, @{ gpu_load_pct = 48 }) -DrawingProcesses @($behind, $behind, $behind)
        $v.busy | Should -BeFalse
        $v.game_in_front | Should -BeFalse
        Format-PCDoctorLoad $v | Should -Be 'a program drawing behind another window, GPU 48%'
    }
    It 'starts once the game is in front in most readings' {
        $front = @{ name = 'GTA5.exe'; pct = 9; in_front = $true }
        $behind = @{ name = 'GTA5.exe'; pct = 9; in_front = $false }
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 5 }, @{ gpu_load_pct = 6 }, @{ gpu_load_pct = 5 }) -DrawingProcesses @($behind, $front, $front)
        $v.busy | Should -BeTrue
        $v.game_in_front | Should -BeTrue
        Format-PCDoctorLoad $v | Should -Be 'a program drawing in front, GPU 5%'
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 5 }, @{ gpu_load_pct = 6 }, @{ gpu_load_pct = 5 }) -DrawingProcesses @($behind, $behind, $front)
        $v.busy | Should -BeFalse
    }
    It 'counts a CPU stress test while something else draws behind it' {
        # Code review, 2026-12-08: Prime95 in front, a browser drawing 3% behind.
        $browser = @{ name = 'chrome.exe'; pct = 3; in_front = $false }
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 4; cpu_load_pct = 100 }, @{ gpu_load_pct = 5; cpu_load_pct = 99 }, @{ gpu_load_pct = 4; cpu_load_pct = 100 }) -DrawingProcesses @($browser, $browser, $browser)
        $v.busy | Should -BeTrue
        $v.game_in_front | Should -BeFalse
        # A game loading behind keeps the graphics card busy too: still waits.
        $game = @{ name = 'GTA5.exe'; pct = 30; in_front = $false }
        $w = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 45; cpu_load_pct = 70 }, @{ gpu_load_pct = 50; cpu_load_pct = 65 }) -DrawingProcesses @($game, $game)
        $w.busy | Should -BeFalse
    }
    It 'still counts a CPU stress test that draws nothing' {
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 1; cpu_load_pct = 100 }, @{ gpu_load_pct = 1; cpu_load_pct = 99 }) -DrawingProcesses @($null, $null)
        $v.busy | Should -BeTrue
        $null -eq $v.game_in_front | Should -BeTrue
    }
    It 'is not started by one drawing reading' {
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 5 }, @{ gpu_load_pct = 4 }, @{ gpu_load_pct = 3 }) -DrawingProcesses @($null, @{ name = 'X.exe'; pct = 5 }, $null)
        $v.busy | Should -BeFalse
        $v.drawing_process | Should -BeNullOrEmpty
    }
}

Describe 'Format-PCDoctorWaitLine' {
    It 'shows the time left so the wait never looks stuck' {
        $idle = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 8; cpu_load_pct = 9 })
        Format-PCDoctorWaitLine -Load $idle -SecondsLeft 149.2 | Should -Be '  Waiting for your game: GPU 8%, CPU 9% - 2:30 left'
        Format-PCDoctorWaitLine -Load $idle -SecondsLeft -3 | Should -Be '  Waiting for your game: GPU 8%, CPU 9% - 0:00 left'
    }
    It 'says the game must come to the front when it draws behind' {
        $behind = @{ name = 'GTA5.exe'; pct = 6; in_front = $false }
        $v = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 45 }) -DrawingProcesses @($behind)
        Format-PCDoctorWaitLine -Load $v -SecondsLeft 61 | Should -Be '  Waiting for the game in front: a program drawing behind another window, GPU 45% - 1:01 left'
    }
    It 'leaves out the load when there is no reading' {
        Format-PCDoctorWaitLine -Load (Test-PCDoctorUnderLoad -Samples @()) -SecondsLeft 5 | Should -Be '  Waiting for your game - 0:05 left'
    }
}

Describe 'Test-PCDoctorUnderLoad' {
    It 'calls a desktop with nothing running idle' {
        $verdict = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 3; cpu_load_pct = 6 }, @{ gpu_load_pct = 2; cpu_load_pct = 9 }, @{ gpu_load_pct = 4; cpu_load_pct = 5 })
        $verdict.busy | Should -BeFalse
        $verdict.gpu_load_pct | Should -Be 3
        $verdict.cpu_load_pct | Should -Be 6
        Format-PCDoctorLoad $verdict | Should -Be 'GPU 3%, CPU 6%'
    }
    It 'counts a game (GPU) and a CPU stress test (CPU only) as load' {
        (Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 97; cpu_load_pct = 20 })).busy | Should -BeTrue
        (Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 1; cpu_load_pct = 100 })).busy | Should -BeTrue
    }
    It 'is not started by one busy second' {
        (Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 2 }, @{ gpu_load_pct = 90 }, @{ gpu_load_pct = 3 })).busy | Should -BeFalse
    }
    It 'takes the middle of an even number of readings' {
        (Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = 20 }, @{ gpu_load_pct = 50 })).gpu_load_pct | Should -Be 35
    }
    It 'says nothing when the PC gave no load reading' {
        $verdict = Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = $null; cpu_load_pct = $null }, $null)
        $verdict.busy | Should -BeNullOrEmpty
        $verdict.busy -eq $false | Should -BeFalse
        Format-PCDoctorLoad $verdict | Should -Be ''
        (Test-PCDoctorUnderLoad -Samples @()).busy | Should -BeNullOrEmpty
    }
    It 'judges on the reading it has when the other is missing' {
        (Test-PCDoctorUnderLoad -Samples @(@{ gpu_load_pct = $null; cpu_load_pct = 8 })).busy | Should -BeFalse
    }
}

Describe 'Displays and monitors' {
    It 'matches a monitor interface name to its WMI instance' {
        $interface = '\\?\DISPLAY#GSM5B7F#5&2b8f1c7&0&UID4352#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
        ConvertTo-PCDoctorMonitorKey $interface | Should -Be 'DISPLAY\GSM5B7F\5&2B8F1C7&0&UID4352'
        ConvertTo-PCDoctorMonitorKey 'DISPLAY\GSM5B7F\5&2b8f1c7&0&UID4352_0' | Should -Be 'DISPLAY\GSM5B7F\5&2B8F1C7&0&UID4352'
        ConvertTo-PCDoctorMonitorKey '' | Should -BeNullOrEmpty
    }
    It 'reads an EDID string from WMI character codes' {
        ConvertFrom-PCDoctorWmiString @(69, 120, 97, 109, 112, 108, 101, 0, 0) | Should -Be 'Example'
        ConvertFrom-PCDoctorWmiString $null | Should -BeNullOrEmpty
    }
    It 'reports a 360 Hz monitor left at 59 Hz, with its model name' {
        $screen = [pscustomobject]@{ Adapter = 'NVIDIA GeForce RTX 5080'; Width = 2560; Height = 1440; Refresh = 59; MaxAtResolution = 360; Max = 360
            MonitorInterface = '\\?\DISPLAY#ABC1234#5&1&0&UID1#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}' }
        $monitors = @{ 'DISPLAY\ABC1234\5&1&0&UID1' = [ordered]@{ name = 'Example 27Q'; max_refresh_hz = 360 } }
        $display = @(ConvertTo-PCDoctorDisplays -Screens @($screen) -Monitors $monitors)[0]
        $display.resolution | Should -Be '2560x1440'
        $display.refresh_hz | Should -Be 59
        $display.max_refresh_hz_at_resolution | Should -Be 360
        $display.monitor | Should -Be 'Example 27Q'
        $display.monitor_max_refresh_hz | Should -Be 360
    }
    It 'pairs one screen with one monitor even when the names do not match' {
        $screen = [pscustomobject]@{ Adapter = 'GPU'; Width = 1920; Height = 1080; Refresh = 60; MaxAtResolution = 60; Max = 60; MonitorInterface = $null }
        $display = @(ConvertTo-PCDoctorDisplays -Screens @($screen) -Monitors @{ 'X' = [ordered]@{ name = 'Only one'; max_refresh_hz = 144 } })[0]
        $display.monitor | Should -Be 'Only one'
    }
    It 'drops a WMI-listed maximum below what Windows offers, and keeps one that is equal or higher' {
        # A 360 Hz screen whose WMI mode list stops at 75 Hz (seen on real hardware).
        $screen = [pscustomobject]@{ Adapter = 'GPU'; Width = 2560; Height = 1440; Refresh = 360; MaxAtResolution = 360; Max = 360; MonitorInterface = $null }
        $display = @(ConvertTo-PCDoctorDisplays -Screens @($screen) -Monitors @{ 'X' = [ordered]@{ name = 'XG27ACDNG'; max_refresh_hz = 75 } })[0]
        $display.monitor | Should -Be 'XG27ACDNG'
        $display.max_refresh_hz | Should -Be 360
        $display.monitor_max_refresh_hz | Should -BeNullOrEmpty
        # Windows offers only 60 Hz, the screen lists 144 Hz: kept, it is the cable or port clue.
        $slow = [pscustomobject]@{ Adapter = 'GPU'; Width = 2560; Height = 1440; Refresh = 60; MaxAtResolution = 60; Max = 60; MonitorInterface = $null }
        $display = @(ConvertTo-PCDoctorDisplays -Screens @($slow) -Monitors @{ 'X' = [ordered]@{ name = 'Fast'; max_refresh_hz = 144 } })[0]
        $display.monitor_max_refresh_hz | Should -Be 144
        # Equal is kept too.
        $display = @(ConvertTo-PCDoctorDisplays -Screens @($slow) -Monitors @{ 'X' = [ordered]@{ name = 'Same'; max_refresh_hz = 60 } })[0]
        $display.monitor_max_refresh_hz | Should -Be 60
    }
    It 'leaves the monitor out when two screens cannot be told apart, and turns 0 and 1 Hz into no reading' {
        $screens = @(
            [pscustomobject]@{ Adapter = 'GPU'; Width = 1920; Height = 1080; Refresh = 1; MaxAtResolution = 0; Max = 0; MonitorInterface = $null },
            [pscustomobject]@{ Adapter = 'GPU'; Width = 1920; Height = 1080; Refresh = 60; MaxAtResolution = 60; Max = 60; MonitorInterface = $null })
        $monitors = @{ 'A' = [ordered]@{ name = 'A'; max_refresh_hz = 60 }; 'B' = [ordered]@{ name = 'B'; max_refresh_hz = 60 } }
        $displays = @(ConvertTo-PCDoctorDisplays -Screens $screens -Monitors $monitors)
        $displays.Count | Should -Be 2
        $displays[0].monitor | Should -BeNullOrEmpty
        $displays[0].refresh_hz | Should -BeNullOrEmpty
        $displays[0].max_refresh_hz | Should -BeNullOrEmpty
    }
    It 'gives an empty list, not an error, when Windows answers nothing' {
        @(ConvertTo-PCDoctorDisplays -Screens @() -Monitors @{}).Count | Should -Be 0
    }
}

Describe 'Temperature driver files' {
    BeforeAll {
        function New-ToolsFolder([string]$InstallerText = 'installer', [string]$DllText = 'dll') {
            $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('pcd-tt-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            New-Item -ItemType Directory -Path (Join-Path $dir 'tools/lhm') -Force | Out-Null
            $installer = Join-Path $dir 'tools/PawnIO_setup.exe'
            [System.IO.File]::WriteAllText($installer, 'installer')
            $dll = Join-Path $dir 'tools/lhm/LibreHardwareMonitorLib.dll'
            [System.IO.File]::WriteAllText($dll, 'dll')
            $pins = [ordered]@{
                pawnio    = [ordered]@{ version = '2.2.0.0'; file = 'PawnIO_setup.exe'; sha256 = (Get-FileHash $installer).Hash; signer = 'namazso' }
                libraries = @([ordered]@{ id = 'librehardwaremonitorlib'; dll = 'runtimes/win-x64/lib/net472/LibreHardwareMonitorLib.dll'; dll_sha256 = (Get-FileHash $dll).Hash })
            }
            [System.IO.File]::WriteAllText((Join-Path $dir 'temperature-tools.json'), ($pins | ConvertTo-Json -Depth 4))
            # The pins are of the real bytes; now make the files what the test wants.
            if ($InstallerText -ne 'installer') { [System.IO.File]::WriteAllText($installer, $InstallerText) }
            if ($DllText -ne 'dll') { [System.IO.File]::WriteAllText($dll, $DllText) }
            return $dir
        }
    }
    It 'uses the pinned files when every hash and the signature check out' {
        $dir = New-ToolsFolder
        $tools = Get-PCDoctorTemperatureTools -CollectorDir $dir -IsTrusted { param($file, $publisher) $file -and $publisher -eq 'namazso' }
        $tools.Installer | Should -BeLike '*PawnIO_setup.exe'
        $tools.LibraryDir | Should -BeLike '*lhm'
        $tools.Version | Should -Be '2.2.0.0'
        $tools.Problem | Should -BeNullOrEmpty
    }
    It 'uses none of them when the installer or one library is not the pinned file' {
        Get-PCDoctorTemperatureTools -CollectorDir (New-ToolsFolder -InstallerText 'swapped') -IsTrusted { $true } | Should -BeNullOrEmpty
        Get-PCDoctorTemperatureTools -CollectorDir (New-ToolsFolder -DllText 'swapped') -IsTrusted { $true } | Should -BeNullOrEmpty
    }
    It 'refuses a pinned installer whose signature is wrong, and says why' {
        $tools = Get-PCDoctorTemperatureTools -CollectorDir (New-ToolsFolder) -IsTrusted { $false }
        $tools.Problem | Should -Match 'valid signature from namazso'
    }
    It 'finds nothing in a folder without the files' {
        $empty = Join-Path ([System.IO.Path]::GetTempPath()) ('pcd-tt-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $empty | Out-Null
        Get-PCDoctorTemperatureTools -CollectorDir $empty | Should -BeNullOrEmpty
    }
}

Describe 'Temperature reader output' {
    It 'reads the sensors the reader wrote, in the web server shape the sample mapping takes' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('pcd-rd-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $reader = @{ OutFile = (Join-Path $dir 'sensors.json'); StopFile = (Join-Path $dir 'stop'); Dir = $dir; Process = $null }
        Get-PCDoctorLhmReaderSensors -Reader $reader | Should -BeNullOrEmpty
        $json = '[{"SensorId":"/amdcpu/0/temperature/2","Type":"Temperature","Text":"Core (Tctl/Tdie)","Value":71.5},' +
            '{"SensorId":"/amdcpu/0/load/0","Type":"Load","Text":"CPU Total","Value":42}]'
        [System.IO.File]::WriteAllText($reader.OutFile, $json)
        $sensors = Get-PCDoctorLhmReaderSensors -Reader $reader
        @($sensors).Count | Should -Be 2
        $sample = ConvertTo-PCDoctorSample -Sensors $sensors
        $sample['cpu_temp_c'] | Should -Be 71.5
        $sample['cpu_load_pct'] | Should -Be 42
        (Get-Item $reader.OutFile).LastWriteTime = (Get-Date).AddMinutes(-1)
        Get-PCDoctorLhmReaderSensors -Reader $reader | Should -BeNullOrEmpty
        [System.IO.File]::WriteAllText($reader.OutFile + '.error', 'System.IO.FileNotFoundException: Could not load file or assembly HidSharp')
        Get-PCDoctorLhmReaderProblem -Reader $reader | Should -Match 'FileNotFoundException'
        Get-PCDoctorLhmReaderProblem -Reader $null | Should -Be 'it could not be started'
        Stop-PCDoctorLhmReader -Reader $reader
        Test-Path $dir | Should -BeFalse
        { Stop-PCDoctorLhmReader -Reader $null } | Should -Not -Throw
    }
}

Describe 'Choosing nvidia-smi' {
    It 'takes the first place whose file passes the check' {
        $places = @('C:\Windows\System32\nvidia-smi.exe', 'C:\Windows\System32\DriverStore\FileRepository\nv_dispi.inf_amd64_x\nvidia-smi.exe')
        Find-PCDoctorNvidiaSmi -Candidates $places -IsTrusted { param($file) $file -like '*DriverStore*' } | Should -BeLike '*DriverStore*'
        Find-PCDoctorNvidiaSmi -Candidates $places -IsTrusted { param($file) $file -and $false } | Should -BeNullOrEmpty
        Find-PCDoctorNvidiaSmi -Candidates @() -IsTrusted { param($file) [bool]$file } | Should -BeNullOrEmpty
    }
    It 'says where it looked when there is none' {
        Mock -ModuleName PCDoctorCollector Get-PCDoctorWindowsFolder { '' }
        @(Get-PCDoctorNvidiaSmiReport -Elevated)[0] | Should -Match 'not found in System32, the driver store$'
    }
}

Describe 'ConvertTo-PCDoctorNumber' {
    It 'reads numbers, formatted values and decimal commas' {
        ConvertTo-PCDoctorNumber 45.5 | Should -Be 45.5
        ConvertTo-PCDoctorNumber '45.0 C' | Should -Be 45
        ConvertTo-PCDoctorNumber '45,5 %' | Should -Be 45.5
        ConvertTo-PCDoctorNumber '[N/A]' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorNumber $null | Should -BeNullOrEmpty
    }
    It 'brings data sizes to megabytes so two of them compare' {
        ConvertTo-PCDoctorNumber '8.0 GB' | Should -Be 8192
        ConvertTo-PCDoctorNumber '512.0 MB' | Should -Be 512
    }
}

Describe 'ConvertTo-PCDoctorIsoTime' {
    It 'writes UTC with a Z' {
        $time = [datetime]::new(2026, 11, 1, 18, 0, 0, [DateTimeKind]::Utc)
        ConvertTo-PCDoctorIsoTime $time | Should -Be '2026-11-01T18:00:00Z'
        ConvertTo-PCDoctorIsoTime $null | Should -BeNullOrEmpty
    }
}

Describe 'Disk and memory module entries' {
    It 'reads the Windows disk number from DeviceId' {
        ConvertTo-PCDoctorDiskNumber '3' | Should -Be 3
        ConvertTo-PCDoctorDiskNumber '3' | Should -BeOfType [int]
        ConvertTo-PCDoctorDiskNumber 0 | Should -Be 0
        ConvertTo-PCDoctorDiskNumber '' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorDiskNumber 'abc' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorDiskNumber '-1' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorDiskNumber $null | Should -BeNullOrEmpty
    }

    It 'builds a physical disk entry with its number last' {
        $fake = [pscustomobject]@{
            FriendlyName = ' Samsung SSD 980 PRO 2TB '; MediaType = 'SSD'; BusType = 'NVMe'
            HealthStatus = 'Healthy'; OperationalStatus = @('OK'); Size = 2000398934016
            FirmwareVersion = '5B2QGXA7'; DeviceId = '3'; SerialNumber = 'FAKE-DISK-SERIAL-0000'
        }
        $entry = ConvertTo-PCDoctorPhysicalDisk -Disk $fake -Reliability $null
        @($entry.Keys) | Should -Be @('name', 'media_type', 'bus_type', 'health_status', 'operational_status', 'size_bytes', 'firmware', 'reliability', 'number')
        $entry['name'] | Should -Be 'Samsung SSD 980 PRO 2TB'
        $entry['number'] | Should -Be 3
        (ConvertTo-Json -InputObject $entry -Depth 8) | Should -Not -Match 'FAKE-DISK-SERIAL-0000'
        $fake.DeviceId = ''
        (ConvertTo-PCDoctorPhysicalDisk -Disk $fake -Reliability $null)['number'] | Should -BeNullOrEmpty
        $fake.DeviceId = 'abc'
        (ConvertTo-PCDoctorPhysicalDisk -Disk $fake -Reliability $null)['number'] | Should -BeNullOrEmpty
    }

    It 'builds a memory module entry with its bank label last' {
        $fake = [pscustomobject]@{
            DeviceLocator = 'DIMM 1'; BankLabel = '  P0 CHANNEL A '; Capacity = 17179869184
            Speed = 4800; ConfiguredClockSpeed = 6000; Manufacturer = 'Kingston'; PartNumber = 'KF560C36-16 '
            SMBIOSMemoryType = 34; FormFactor = 8; SerialNumber = 'FAKE-RAM-SERIAL-0000'
        }
        $entry = ConvertTo-PCDoctorMemoryModule -Module $fake
        @($entry.Keys) | Should -Be @('slot', 'capacity_bytes', 'speed_mhz', 'configured_speed_mhz', 'manufacturer', 'part_number', 'type', 'form_factor', 'bank')
        $entry['slot'] | Should -Be 'DIMM 1'
        $entry['bank'] | Should -Be 'P0 CHANNEL A'
        $entry['capacity_bytes'] | Should -Be 17179869184
        $entry['form_factor'] | Should -Be 'DIMM'
        (ConvertTo-Json -InputObject $entry -Depth 8) | Should -Not -Match 'FAKE-RAM-SERIAL-0000'
        $fake.BankLabel = ''
        (ConvertTo-PCDoctorMemoryModule -Module $fake)['bank'] | Should -BeNullOrEmpty
        $fake.BankLabel = $null
        (ConvertTo-PCDoctorMemoryModule -Module $fake)['bank'] | Should -BeNullOrEmpty
        $fake.BankLabel = 'B' * 60
        (ConvertTo-PCDoctorMemoryModule -Module $fake)['bank'] | Should -Be ('B' * 40)
    }
}

Describe 'LibreHardwareMonitor mapping' {
    BeforeAll {
        # Names as LibreHardwareMonitor's source defines them.
        $script:Intel = @(
            New-Sensor '/intelcpu/0/temperature/8' 'Temperature' 'CPU Package' 71.0
            New-Sensor '/intelcpu/0/temperature/0' 'Temperature' 'P-Core #1' 69.0
            New-Sensor '/intelcpu/0/temperature/9' 'Temperature' 'P-Core #1 Distance to TjMax' 31.0
            New-Sensor '/intelcpu/0/load/0' 'Load' 'CPU Total' 42.0
            New-Sensor '/intelcpu/0/load/1' 'Load' 'CPU Core Max' 97.0
            New-Sensor '/intelcpu/0/clock/0' 'Clock' 'Bus Speed' 100.0
            New-Sensor '/intelcpu/0/clock/1' 'Clock' 'P-Core #1' 5000.0
            New-Sensor '/intelcpu/0/clock/2' 'Clock' 'E-Core #1' 4000.0
            New-Sensor '/intelcpu/0/power/0' 'Power' 'CPU Package' 120.5
            New-Sensor '/gpu-intel-integrated/0/load/0' 'Load' 'GPU Core' 3.0
            New-Sensor '/gpu-nvidia/0/temperature/0' 'Temperature' 'GPU Core' 66.0
            New-Sensor '/gpu-nvidia/0/temperature/2' 'Temperature' 'GPU Hot Spot' 78.0
            New-Sensor '/gpu-nvidia/0/load/0' 'Load' 'GPU Core' 98.0
            New-Sensor '/gpu-nvidia/0/clock/0' 'Clock' 'GPU Core' 1905.0
            New-Sensor '/gpu-nvidia/0/power/0' 'Power' 'GPU Package' 210.0
            New-Sensor '/gpu-nvidia/0/fan/1' 'Fan' 'GPU Fan' 1500.0
            New-Sensor '/gpu-nvidia/0/smalldata/1' 'SmallData' 'GPU Memory Used' 6144.0
            New-Sensor '/gpu-nvidia/0/smalldata/2' 'SmallData' 'GPU Memory Total' 8192.0
            New-Sensor '/ram/load/0' 'Load' 'Memory' 55.0
            New-Sensor '/vram/load/1' 'Load' 'Memory' 12.0
        )
    }

    It 'maps an Intel CPU and an NVIDIA card' {
        $sample = ConvertTo-PCDoctorSample -Sensors $script:Intel
        $sample['cpu_temp_c'] | Should -Be 71
        $sample['cpu_load_pct'] | Should -Be 42
        $sample['cpu_core_max_load_pct'] | Should -Be 97
        $sample['cpu_clock_mhz'] | Should -Be 4500     # average of the cores, not the bus speed
        $sample['cpu_power_w'] | Should -Be 120.5
        $sample['gpu_temp_c'] | Should -Be 66
        $sample['gpu_hotspot_c'] | Should -Be 78
        $sample['gpu_load_pct'] | Should -Be 98        # the graphics card, not the integrated GPU
        $sample['gpu_clock_mhz'] | Should -Be 1905
        $sample['gpu_power_w'] | Should -Be 210
        $sample['gpu_fan_rpm'] | Should -Be 1500
        $sample['gpu_vram_used_pct'] | Should -Be 75
        $sample['ram_used_pct'] | Should -Be 55        # physical memory, not virtual
    }

    It 'maps an AMD CPU and falls back when a named sensor is missing' {
        $amd = @(
            New-Sensor '/amdcpu/0/temperature/2' 'Temperature' 'Core (Tctl/Tdie)' 88.5
            New-Sensor '/amdcpu/0/clock/1' 'Clock' 'Cores (Average)' 4650.0
            New-Sensor '/amdcpu/0/clock/3' 'Clock' 'Core #1' 4700.0
            New-Sensor '/amdcpu/0/power/0' 'Power' 'Package' 95.0
            New-Sensor '/amdcpu/0/load/2' 'Load' 'CPU Core #1' 60.0
            New-Sensor '/amdcpu/0/load/3' 'Load' 'CPU Core #2' 91.0
            New-Sensor '/gpu-amd/0/load/0' 'Load' 'GPU Core' 77.0
            New-Sensor '/gpu-amd/0/load/1' 'Load' 'GPU Memory' 64.0
        )
        $sample = ConvertTo-PCDoctorSample -Sensors $amd
        $sample['cpu_temp_c'] | Should -Be 88.5
        $sample['cpu_clock_mhz'] | Should -Be 4650
        $sample['cpu_power_w'] | Should -Be 95
        $sample['cpu_core_max_load_pct'] | Should -Be 91   # no "CPU Core Max": the busiest core
        $sample['cpu_load_pct'] | Should -BeNullOrEmpty
        $sample['gpu_load_pct'] | Should -Be 77
        $sample['gpu_vram_used_pct'] | Should -Be 64       # no used/total: the load sensor
    }

    It 'prefers a graphics card over integrated graphics and keeps to the chosen one' {
        Select-PCDoctorGpuPrefix $script:Intel | Should -Be '/gpu-nvidia/0'
        $sample = ConvertTo-PCDoctorSample -Sensors $script:Intel -GpuPrefix '/gpu-intel-integrated/0'
        $sample['gpu_load_pct'] | Should -Be 3
        Select-PCDoctorGpuPrefix @(New-Sensor '/ram/load/0' 'Load' 'Memory' 1.0) | Should -BeNullOrEmpty
    }

    It 'returns every column, empty, when there are no sensors' {
        $sample = ConvertTo-PCDoctorSample -Sensors @()
        $sample.Keys.Count | Should -Be (Get-PCDoctorSensorColumns).Count
        @($sample.Values | Where-Object { $null -ne $_ }).Count | Should -Be 0
    }

    It 'flattens the data.json tree, using RawValue and falling back to Value' {
        $tree = [pscustomobject]@{
            Text = 'Sensor'; Children = @(
                [pscustomobject]@{
                    Text = 'PC'; Children = @(
                        [pscustomobject]@{
                            Text = 'CPU'; HardwareId = '/intelcpu/0'; Children = @(
                                [pscustomobject]@{ Text = 'CPU Package'; SensorId = '/intelcpu/0/temperature/8'; Type = 'Temperature'; Value = '70,0 C'; RawValue = 71.5; Children = @() }
                                [pscustomobject]@{ Text = 'CPU Total'; SensorId = '/intelcpu/0/load/0'; Type = 'Load'; Value = '42,5 %'; Children = @() }
                            )
                        }
                    )
                }
            )
        }
        $sensors = ConvertFrom-PCDoctorLhmTree $tree
        $sensors.Count | Should -Be 2
        ($sensors | Where-Object Text -eq 'CPU Package').Value | Should -Be 71.5
        ($sensors | Where-Object Text -eq 'CPU Total').Value | Should -Be 42.5
    }
}

Describe 'Windows counters next to LibreHardwareMonitor' {
    BeforeAll {
        function script:Cpu($name, $utility, $perf, $frequency) {
            [pscustomobject]@{ Name = $name; PercentProcessorUtility = $utility; PercentProcessorTime = $null; PercentProcessorPerformance = $perf; ActualFrequency = $frequency }
        }
    }

    It 'reads load, speed relative to rated speed, clock and the busiest core from the processor counters' {
        $cpu = ConvertFrom-PCDoctorProcessorInfo -Items @(
            Cpu '_Total' 130.0 112.5 5225
            Cpu '0,_Total' 120.0 112.5 5225
            Cpu '0,0' 40.0 112.5 5225
            Cpu '0,1' 91.0 112.5 5225
        )
        $cpu['cpu_load_pct'] | Should -Be 100          # utility above 100 is capped
        $cpu['cpu_perf_pct'] | Should -Be 112.5
        $cpu['cpu_clock_mhz'] | Should -Be 5225
        $cpu['cpu_core_max_load_pct'] | Should -Be 91  # per-group totals are not cores
    }

    It 'leaves a zero speed or clock empty and copes with no counters' {
        $cpu = ConvertFrom-PCDoctorProcessorInfo -Items @(Cpu '_Total' 20.0 0 0)
        $cpu['cpu_load_pct'] | Should -Be 20
        $cpu['cpu_perf_pct'] | Should -BeNullOrEmpty
        $cpu['cpu_clock_mhz'] | Should -BeNullOrEmpty
        $cpu['cpu_core_max_load_pct'] | Should -BeNullOrEmpty
        $none = ConvertFrom-PCDoctorProcessorInfo -Items @()
        @($none.Values | Where-Object { $null -ne $_ }).Count | Should -Be 0
    }

    It 'fills cpu_perf_pct into a LibreHardwareMonitor sample and keeps every LibreHardwareMonitor reading' {
        # The shape of the owner's driver capture of 2026-12-01: everything but
        # cpu_perf_pct and the GPU hot spot came from LibreHardwareMonitor.
        $lhm = ConvertTo-PCDoctorSample -Sensors @(
            New-Sensor '/intelcpu/0/temperature/8' 'Temperature' 'CPU Package' 49.6
            New-Sensor '/intelcpu/0/load/0' 'Load' 'CPU Total' 17.8
            New-Sensor '/intelcpu/0/clock/1' 'Clock' 'P-Core #1' 5225.0
            New-Sensor '/ram/load/0' 'Load' 'Memory' 86.0
        )
        $lhm['cpu_perf_pct'] | Should -BeNullOrEmpty
        Test-PCDoctorSampleNeeds -Sample $lhm -Columns (Get-PCDoctorWindowsCpuColumns) | Should -BeTrue
        $windows = @{ cpu_load_pct = 25.0; cpu_perf_pct = 104.5; cpu_clock_mhz = 4000.0 }
        $merge = Merge-PCDoctorSample -Sample $lhm -Fallback $windows
        $merge.Sample['cpu_perf_pct'] | Should -Be 104.5
        $merge.Sample['cpu_load_pct'] | Should -Be 17.8     # LibreHardwareMonitor's, not Windows'
        $merge.Sample['cpu_clock_mhz'] | Should -Be 5225
        $merge.Sample['cpu_temp_c'] | Should -Be 49.6
        $merge.Sample['ram_used_pct'] | Should -Be 86
        $merge.Sample['gpu_hotspot_c'] | Should -BeNullOrEmpty
        (@($merge.FilledFrom) -join ',') | Should -Be 'cpu_perf_pct'
        $merge.Sample.Keys.Count | Should -Be (Get-PCDoctorSensorColumns).Count
        # The row writes the merged value in the cpu_perf_pct column.
        $row = Format-PCDoctorSensorRow -ElapsedSeconds 1 -Sample $merge.Sample
        $header = (Get-PCDoctorSensorHeader).Split(',')
        $row.Split(',')[[array]::IndexOf($header, 'cpu_perf_pct')] | Should -Be '104.5'
    }

    It 'fills CPU columns LibreHardwareMonitor could not read at all' {
        $empty = ConvertTo-PCDoctorSample -Sensors @()
        $merge = Merge-PCDoctorSample -Sample $empty -Fallback @{ cpu_load_pct = 25.0; cpu_perf_pct = 98.0; cpu_clock_mhz = $null }
        $merge.Sample['cpu_load_pct'] | Should -Be 25
        $merge.Sample['cpu_perf_pct'] | Should -Be 98
        $merge.Sample['cpu_clock_mhz'] | Should -BeNullOrEmpty
        (@($merge.FilledFrom | Sort-Object) -join ',') | Should -Be 'cpu_load_pct,cpu_perf_pct'
    }

    It 'survives a missing Windows reading or a missing sample' {
        $lhm = @{ cpu_temp_c = 60.0 }
        $merge = Merge-PCDoctorSample -Sample $lhm -Fallback $null
        $merge.Sample['cpu_temp_c'] | Should -Be 60
        $merge.Sample['cpu_perf_pct'] | Should -BeNullOrEmpty
        @($merge.FilledFrom).Count | Should -Be 0
        $only = Merge-PCDoctorSample -Sample $null -Fallback @{ cpu_perf_pct = 100.0 }
        $only.Sample['cpu_perf_pct'] | Should -Be 100
    }

    It 'asks Windows only when a column it can give is empty' {
        $full = @{ cpu_load_pct = 1.0; cpu_perf_pct = 2.0; cpu_clock_mhz = 3.0 }
        Test-PCDoctorSampleNeeds -Sample $full -Columns (Get-PCDoctorWindowsCpuColumns) | Should -BeFalse
        Test-PCDoctorSampleNeeds -Sample @{ cpu_load_pct = 1.0 } -Columns (Get-PCDoctorWindowsCpuColumns) | Should -BeTrue
        Test-PCDoctorSampleNeeds -Sample $null -Columns @('cpu_perf_pct') | Should -BeTrue
        (Get-PCDoctorWindowsCpuColumns) | Should -Contain 'cpu_perf_pct'
        foreach ($column in (Get-PCDoctorWindowsCpuColumns)) { (Get-PCDoctorSensorColumns) | Should -Contain $column }
    }

    It 'reads the _Total processor counter on this PC' {
        $reading = Get-PCDoctorWindowsCpuReading
        (@($reading.Keys | Sort-Object) -join ',') | Should -Be 'cpu_clock_mhz,cpu_load_pct,cpu_perf_pct'
        $reading['cpu_load_pct'] | Should -Not -BeNullOrEmpty
        if ($null -ne $reading['cpu_perf_pct']) { $reading['cpu_perf_pct'] | Should -BeGreaterThan 0 }
    }
}

Describe 'sensors.csv rows' {
    It 'uses the fixed column order and a dot for decimals' {
        $sample = @{}
        foreach ($column in (Get-PCDoctorSensorColumns)) { $sample[$column] = $null }
        $sample['cpu_temp_c'] = 71.456
        $sample['ram_used_pct'] = 55
        $row = Format-PCDoctorSensorRow -ElapsedSeconds 2.5 -Sample $sample
        $row | Should -Be '2.50,71.46,,,,,,,,,,,,,55'
        # The header also names game_foreground, appended after the capture.
        (Get-PCDoctorSensorHeader).Split(',').Count | Should -Be ($row.Split(',').Count + 1)
        (Get-PCDoctorSensorHeader) | Should -Match '^elapsed_s,cpu_temp_c,cpu_load_pct,'
        (Get-PCDoctorSensorHeader).Split(',')[-1] | Should -Be 'game_foreground'
        (Get-PCDoctorSensorColumns) | Should -Not -Contain 'game_foreground'
    }
    It 'appends game_foreground so every row has every header column' {
        $rows = Add-PCDoctorForegroundColumn -Rows @('0.00,1', '1.00,2', '2.00,3') -Flags @('1', '0', '')
        $rows | Should -Be @('0.00,1,1', '1.00,2,0', '2.00,3,')
        # Fewer flags than rows: the rest are unknown, never shifted.
        $short = Add-PCDoctorForegroundColumn -Rows @('a', 'b') -Flags @('1')
        $short | Should -Be @('a,1', 'b,')
        $none = Add-PCDoctorForegroundColumn -Rows @() -Flags @()
        $none.Count | Should -Be 0
        $sample = @{}
        foreach ($column in (Get-PCDoctorSensorColumns)) { $sample[$column] = $null }
        $row = Format-PCDoctorSensorRow -ElapsedSeconds 1 -Sample $sample
        $full = Add-PCDoctorForegroundColumn -Rows @($row) -Flags @('1')
        $full[0].Split(',').Count | Should -Be (Get-PCDoctorSensorHeader).Split(',').Count
    }
}

Describe 'game_foreground' {
    It 'marks samples by the game''s process IDs' {
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @(20, 20, 99, $null, 0, 21) -TargetIds @(20, 21)
        $flags | Should -Be @('1', '1', '0', '', '0', '1')
    }
    It 'leaves every sample unknown when there is no game' {
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @(20, 99, $null) -TargetIds @()
        $flags | Should -Be @('', '', '')
    }
    It 'returns nothing for no samples' {
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @() -TargetIds @(20)
        $flags.Count | Should -Be 0
    }
    It 'falls back to the game''s name, looking each process up once' {
        $script:lookups = 0
        $nameOf = { param($ProcessId) $script:lookups++; @{ 20 = 'GTA5'; 99 = 'Discord' }[[int]$ProcessId] }
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @(20, 99, 20, 55, $null, 0) -TargetName 'GTA5.exe' -ProcessNameOf $nameOf
        $flags | Should -Be @('1', '0', '1', '', '', '0')
        $script:lookups | Should -Be 3
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @(20) -TargetName 'gta5' -ProcessNameOf $nameOf
        $flags | Should -Be @('1')
    }
    It 'prefers process IDs over the name' {
        $nameOf = { param($ProcessId) if ($ProcessId) { 'GTA5' } }
        $flags = ConvertTo-PCDoctorForegroundFlags -ProcessIds @(20, 30) -TargetIds @(20) -TargetName 'GTA5.exe' -ProcessNameOf $nameOf
        $flags | Should -Be @('1', '0')
    }
    It 'counts the known and the game samples for the manifest' {
        $summary = Get-PCDoctorForegroundSummary -Flags @('1', '0', '', '1')
        $summary.samples_known | Should -Be 3
        $summary.samples_game_foreground | Should -Be 2
        (Get-PCDoctorForegroundSummary -Flags @()).samples_known | Should -Be 0
    }
    It 'reads a process ID or answers unknown, and never throws' {
        $id = Get-PCDoctorForegroundProcessId
        if ($null -ne $id) { $id | Should -BeGreaterOrEqual 0 }
    }
}

Describe 'Read-PCDoctorAnswer' {
    It 'returns what Read-Host returns, as a string, and does not fail without a console' {
        Mock -ModuleName PCDoctorCollector Read-Host { 'y' }
        Read-PCDoctorAnswer -Prompt 'Install it?' | Should -Be 'y'
        Mock -ModuleName PCDoctorCollector Read-Host { $null }
        Read-PCDoctorAnswer -Prompt 'Install it?' | Should -Be ''
    }

    It 'is what every question in the collector uses' {
        $script = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Collect-PCDoctor.ps1') -Raw
        $script | Should -Not -Match 'Read-Host'
        ([regex]::Matches($script, 'Read-PCDoctorAnswer')).Count | Should -Be 4
    }
}

Describe 'Select-PCDoctorPresentMonRows' {
    BeforeAll {
        $script:Csv = Join-Path $TestDrive 'raw.csv'
        $lines = @('Application,ProcessID,SwapChainAddress,TimeInSeconds,MsBetweenPresents')
        1..40 | ForEach-Object { $lines += "dwm.exe,10,0xA,$_,16.6" }
        1..25 | ForEach-Object { $lines += "Game.exe,20,0xB,$_,7.1" }
        1..5 | ForEach-Object { $lines += "chrome.exe,30,0xC,$_,16.6" }
        Set-Content -LiteralPath $script:Csv -Value $lines -Encoding ASCII
    }

    It 'keeps only the busiest program that is not the Windows shell' {
        $out = Join-Path $TestDrive 'kept.csv'
        $result = Select-PCDoctorPresentMonRows -Path $script:Csv -Destination $out
        $result.application | Should -Be 'Game.exe'
        $result.frames | Should -Be 25
        $result.other_processes_removed | Should -Be 2
        $result.process_ids | Should -Be @(20)
        $kept = Get-Content -LiteralPath $out
        $kept.Count | Should -Be 26
        $kept[0] | Should -Match '^Application,'
        ($kept -join "`n") | Should -Not -Match 'chrome|dwm'
    }

    It 'keeps the named process when one is given' {
        $out = Join-Path $TestDrive 'named.csv'
        $result = Select-PCDoctorPresentMonRows -Path $script:Csv -Destination $out -Process 'chrome'
        $result.application | Should -Be 'chrome.exe'
        (Get-Content -LiteralPath $out).Count | Should -Be 6
    }

    It 'keeps the program with the most GPU time, not the most frames' {
        # 2026-12-02 on the owner's PC: GTA V capped at 165 FPS against a
        # browser redrawing at 360 Hz. The browser had twice the frames.
        $raw = Join-Path $TestDrive 'gpu.csv'
        $lines = @('Application,ProcessID,TimeInSeconds,MsBetweenPresents,MsGPUBusy')
        1..60 | ForEach-Object { $lines += "chrome.exe,30,$_,2.8,0.23" }
        1..30 | ForEach-Object { $lines += "GTA5.exe,40,$_,6.1,3.10" }
        $lines += 'dwm.exe,10,1,2.8,500.0'
        $lines += 'Other.exe,50,1,2.8,NA'
        Set-Content -LiteralPath $raw -Value $lines -Encoding ASCII
        $out = Join-Path $TestDrive 'gpu-kept.csv'
        $result = Select-PCDoctorPresentMonRows -Path $raw -Destination $out
        $result.application | Should -Be 'GTA5.exe'
        $result.frames | Should -Be 30
        $result.other_processes_removed | Should -Be 3
        ((Get-Content -LiteralPath $out) -join "`n") | Should -Not -Match 'chrome'
        $result.gpu_busy_seconds | Should -Be 0.1
        $result.most_frames_elsewhere | Should -Be 60
        # The removed programs: name, frames and GPU time, most GPU time first.
        $result.most_frames_elsewhere_name | Should -Be 'chrome.exe'
        $result.picked_by | Should -Be 'gpu_time'
        $result.other_programs.Count | Should -Be 3
        $result.other_programs[0].name | Should -Be 'dwm.exe'
        $result.other_programs[1].name | Should -Be 'chrome.exe'
        $result.other_programs[2].name | Should -Be 'Other.exe'
        $result.other_programs[0].frames | Should -Be 1
        $result.other_programs[0].gpu_busy_seconds | Should -Be 0.5
        $result.other_programs[1].frames | Should -Be 60
        $result.other_programs[1].gpu_busy_seconds | Should -BeLessThan 0.05
        $result.other_programs[2].gpu_busy_seconds | Should -BeNullOrEmpty
    }

    It 'falls back to the most frames when no GPU time was recorded' {
        $raw = Join-Path $TestDrive 'nogpu.csv'
        $lines = @('Application,ProcessID,TimeInSeconds,MsBetweenPresents,MsGPUBusy')
        1..20 | ForEach-Object { $lines += "Game.exe,20,$_,7.1,NA" }
        1..5 | ForEach-Object { $lines += "chrome.exe,30,$_,16.6,NA" }
        Set-Content -LiteralPath $raw -Value $lines -Encoding ASCII
        $result = Select-PCDoctorPresentMonRows -Path $raw -Destination (Join-Path $TestDrive 'nogpu-kept.csv')
        $result.application | Should -Be 'Game.exe'
        $result.picked_by | Should -Be 'frames'
    }

    It 'counts every candidate for most frames elsewhere, never the shell' {
        # explorer.exe draws the most but can never be picked; Other22.exe has
        # no GPU time, so it is not among the 20 listed, and still counts.
        $raw = Join-Path $TestDrive 'many.csv'
        $lines = @('Application,ProcessID,TimeInSeconds,MsBetweenPresents,MsGPUBusy')
        1..10 | ForEach-Object { $lines += "Game.exe,20,$_,7.1,5.0" }
        1..90 | ForEach-Object { $lines += "explorer.exe,30,$_,2.8,0.1" }
        1..21 | ForEach-Object { $lines += "Helper$_.exe,$(100 + $_),1,2.8,0.2" }
        1..40 | ForEach-Object { $lines += "Other22.exe,200,$_,2.8,NA" }
        Set-Content -LiteralPath $raw -Value $lines -Encoding ASCII
        $result = Select-PCDoctorPresentMonRows -Path $raw -Destination (Join-Path $TestDrive 'many-kept.csv')
        $result.application | Should -Be 'Game.exe'
        $result.other_programs.Count | Should -Be 20
        ($result.other_programs | ForEach-Object { $_.name }) | Should -Not -Contain 'Other22.exe'
        $result.most_frames_elsewhere_name | Should -Be 'Other22.exe'
        $result.most_frames_elsewhere | Should -Be 40
    }

    It 'records a named pick' {
        $result = Select-PCDoctorPresentMonRows -Path $script:Csv -Destination (Join-Path $TestDrive 'named2.csv') -Process 'Game.exe'
        $result.picked_by | Should -Be 'named'
    }

    It 'reports nothing kept for a header-only file' {
        $empty = Join-Path $TestDrive 'empty.csv'
        Set-Content -LiteralPath $empty -Value 'Application,ProcessID,MsBetweenPresents' -Encoding ASCII
        $result = Select-PCDoctorPresentMonRows -Path $empty -Destination (Join-Path $TestDrive 'none.csv')
        $result.frames | Should -Be 0
    }
}

Describe 'PresentMon arguments' {
    It 'uses the flags that were verified against PresentMon 2.6.0' {
        $arguments = Get-PCDoctorPresentMonArguments -OutputFile 'C:\runs\my run\pm.csv' -Seconds 300 -Process 'game.exe'
        ($arguments -join ' ') | Should -Be '--output_file "C:\runs\my run\pm.csv" --timed 300 --terminate_after_timed --no_console_stats --stop_existing_session --session_name PCDoctor --process_name "game.exe"'
        (Get-PCDoctorPresentMonArguments -OutputFile 'x.csv' -Seconds 5) -join ' ' | Should -Not -Match 'process_name'
    }
}

Describe 'Only signed tools are run' {
    It 'checks a real signature and its publisher' {
        $notepad = Join-Path $env:SystemRoot 'System32\notepad.exe'
        Test-PCDoctorSignedBy -Path $notepad -Publisher 'Microsoft Corporation' | Should -BeTrue
        Test-PCDoctorSignedBy -Path $notepad -Publisher 'Intel Corporation' | Should -BeFalse
    }

    It 'compares the CN and O fields exactly, not a pattern over the subject' {
        # Review 2026-12-15: a quoted field such as O="Foo, CN=Intel
        # Corporation" satisfied the old pattern, which also ignored case.
        # The mock's subject is the path passed in.
        Mock -ModuleName PCDoctorCollector Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $LiteralPath } }
        }
        $accepted = @(
            'CN=Intel Corporation, O=Intel Corporation, L=Santa Clara, S=California, C=US',
            'CN=Intel(R) Software, O=Intel Corporation, C=US',
            'CN="Intel Corporation", C=US'
        )
        foreach ($subject in $accepted) {
            Test-PCDoctorSignedBy -Path $subject -Publisher 'Intel Corporation' | Should -BeTrue -Because $subject
        }
        $refused = @(
            'CN=Evil, O="Foo, CN=Intel Corporation"',
            'CN=Evil, O="Foo,CN=Intel Corporation", C=US',
            'CN=Evil, O="Say ""hi"", O=Intel Corporation"',
            'CN=intel corporation, O=INTEL CORPORATION',
            'CN=Evil, OU=Intel Corporation',
            'CN=Intel Corporation Ltd, O=Not Intel Corporation',
            'CN=Evil\, CN=Intel Corporation'
        )
        foreach ($subject in $refused) {
            Test-PCDoctorSignedBy -Path $subject -Publisher 'Intel Corporation' | Should -BeFalse -Because $subject
        }
        Test-PCDoctorSignedBy -Path 'CN=Microsoft Windows, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' -Publisher 'Microsoft Corporation' | Should -BeTrue
        Test-PCDoctorSignedBy -Path 'CN=Microsoft Windows Hardware Compatibility Publisher, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' -Publisher 'Microsoft Windows Hardware Compatibility Publisher' | Should -BeTrue
        Test-PCDoctorSignedBy -Path 'CN=NVIDIA Corporation, O=NVIDIA Corporation, L=Santa Clara, S=California, C=US' -Publisher 'NVIDIA Corporation' | Should -BeTrue
    }

    It 'refuses a good subject when the signature is not valid' {
        Mock -ModuleName PCDoctorCollector Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Intel Corporation, O=Intel Corporation' } }
        }
        Test-PCDoctorSignedBy -Path 'x.exe' -Publisher 'Intel Corporation' | Should -BeFalse
    }

    It 'splits a subject into its fields' {
        $fields = @(ConvertFrom-PCDoctorDistinguishedName -Name 'CN=Evil, O="Say ""hi"", CN=Intel Corporation", L=Santa Clara + C=US')
        $fields.Count | Should -Be 4
        $fields[0].Key | Should -Be 'CN'
        $fields[0].Value | Should -Be 'Evil'
        $fields[1].Key | Should -Be 'O'
        $fields[1].Value | Should -Be 'Say "hi", CN=Intel Corporation'
        $fields[2].Value | Should -Be 'Santa Clara'
        $fields[3].Key | Should -Be 'C'
        @(ConvertFrom-PCDoctorDistinguishedName -Name '').Count | Should -Be 0
    }

    It 'refuses an unsigned file and a missing one' {
        $fake = Join-Path $TestDrive 'PresentMon-9.9.9-x64.exe'
        Set-Content -LiteralPath $fake -Value 'not a program'
        Test-PCDoctorSignedBy -Path $fake -Publisher 'Intel Corporation' | Should -BeFalse
        Test-PCDoctorSignedBy -Path (Join-Path $TestDrive 'missing.exe') -Publisher 'Intel Corporation' | Should -BeFalse
    }

    It 'does not run a PresentMon that fails the check, and says why' {
        $tools = Join-Path $TestDrive 'tools-unsigned'
        New-Item -ItemType Directory -Path $tools | Out-Null
        Set-Content -LiteralPath (Join-Path $tools 'PresentMon-2.6.0-x64.exe') -Value 'swapped'
        $found = Find-PCDoctorPresentMon -ToolsDir $tools
        $found.Path | Should -BeNullOrEmpty
        $found.Problem | Should -Match 'Intel signature'
    }

    It 'takes the first PresentMon that passes, even if another sorts higher' {
        $tools = Join-Path $TestDrive 'tools-mixed'
        New-Item -ItemType Directory -Path $tools | Out-Null
        Set-Content -LiteralPath (Join-Path $tools 'PresentMon-2.6.0-x64.exe') -Value 'good'
        Set-Content -LiteralPath (Join-Path $tools 'PresentMon-9.9.9-x64.exe') -Value 'planted'
        $found = Find-PCDoctorPresentMon -ToolsDir $tools -IsTrusted { param($file) $file -like '*2.6.0*' }
        $found.Path | Should -BeLike '*PresentMon-2.6.0-x64.exe'
        $found.Problem | Should -BeNullOrEmpty
    }

    It 'looks on the PATH only when not elevated' {
        $folder = Join-Path $TestDrive 'on-path'
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'PresentMon.exe') -Value 'x'
        $saved = $env:PATH
        try {
            $env:PATH = "$folder;$saved"
            $empty = Join-Path $TestDrive 'no-tools'
            (Find-PCDoctorPresentMon -ToolsDir $empty -IsTrusted { $true }).Path | Should -BeLike '*on-path*'
            $elevated = Find-PCDoctorPresentMon -ToolsDir $empty -Elevated -IsTrusted { $true }
            $elevated.Path | Should -BeNullOrEmpty
            $elevated.Problem | Should -BeNullOrEmpty
        } finally {
            $env:PATH = $saved
        }
    }

    It 'never returns an nvidia-smi that fails the check' {
        $folder = Join-Path $TestDrive 'smi'
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'nvidia-smi.exe') -Value 'x'
        $saved = $env:PATH
        try {
            $env:PATH = "$folder;$saved"
            Find-PCDoctorNvidiaSmi -IsTrusted { $false } | Should -BeNullOrEmpty
            Find-PCDoctorNvidiaSmi -IsTrusted { param($file) $file -like '*smi*' } | Should -Not -BeNullOrEmpty
            Find-PCDoctorNvidiaSmi -Elevated -IsTrusted { param($file) $file -like "$folder*" } | Should -BeNullOrEmpty
        } finally {
            $env:PATH = $saved
        }
    }
}

Describe 'Uploads over https' {
    It 'offer TLS 1.2 even when only TLS 1.0 was on' {
        # Review 2026-12-15: HttpClient on Windows PowerShell 5.1 offers only
        # these protocols.
        $saved = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls
            Enable-PCDoctorModernTls -WindowsBuild 19045
            $now = [Net.ServicePointManager]::SecurityProtocol
            ($now -band [Net.SecurityProtocolType]::Tls12) | Should -Be ([Net.SecurityProtocolType]::Tls12)
            ($now -band [Net.SecurityProtocolType]::Tls) | Should -Be ([Net.SecurityProtocolType]::Tls)
            if ([enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') {
                ($now -band [Net.SecurityProtocolType]'Tls13') | Should -Be 0
                Enable-PCDoctorModernTls -WindowsBuild 22631
                ([Net.ServicePointManager]::SecurityProtocol -band [Net.SecurityProtocolType]'Tls13') | Should -Be ([Net.SecurityProtocolType]'Tls13')
            }
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]'SystemDefault'
            Enable-PCDoctorModernTls -WindowsBuild 22631
            [int][Net.ServicePointManager]::SecurityProtocol | Should -Be 0
        } finally {
            [Net.ServicePointManager]::SecurityProtocol = $saved
        }
    }
}

Describe 'The link after an upload' {
    It 'is built only from parts with the expected shape' {
        $guest = [pscustomobject]@{ share_key = 'k3Jv9Qp_2xZr-7LmN0aBcDeFgHiJkLmN'; run = [pscustomobject]@{ id = 'a' * 32 } }
        Get-PCDoctorResultLink -BaseUrl 'http://192.168.1.20:8080/' -Answer $guest | Should -Be 'http://192.168.1.20:8080/r/k3Jv9Qp_2xZr-7LmN0aBcDeFgHiJkLmN'
        $master = [pscustomobject]@{ share_key = $null; run = [pscustomobject]@{ id = '0123456789abcdef0123456789abcdef' } }
        Get-PCDoctorResultLink -BaseUrl 'https://pc.example.com' -Answer $master | Should -Be 'https://pc.example.com/runs/0123456789abcdef0123456789abcdef'
    }

    It 'gives no link for a hostile or broken answer' {
        foreach ($key in @('x', '../../evil', 'abc def ghi jkl mno', 'aaaaaaaaaaaaaaaa?x=1', "aaaaaaaaaaaaaaaa`nfile:///", "aaaaaaaaaaaaaaaa`n")) {
            $answer = [pscustomobject]@{ share_key = $key; run = [pscustomobject]@{ id = 'a' * 32 } }
            Get-PCDoctorResultLink -BaseUrl 'http://localhost:8080' -Answer $answer | Should -BeNullOrEmpty
        }
        $odd = [pscustomobject]@{ share_key = $null; run = [pscustomobject]@{ id = 'calc.exe' } }
        Get-PCDoctorResultLink -BaseUrl 'http://localhost:8080' -Answer $odd | Should -BeNullOrEmpty
        $good = [pscustomobject]@{ share_key = 'k3Jv9Qp_2xZr-7LmN0aBcDeFgHiJkLmN'; run = $null }
        Get-PCDoctorResultLink -BaseUrl 'file:///C:/Windows' -Answer $good | Should -BeNullOrEmpty
    }
}

Describe 'GPU temperature from Windows (D3DKMT)' {
    It 'writes a LUID the way the GPU engine counters do' {
        ConvertTo-PCDoctorGpuLuidKey 0 53669 | Should -Be '0x00000000_0x0000D1A5'
        ConvertTo-PCDoctorGpuLuidKey -1 1 | Should -Be '0xFFFFFFFF_0x00000001'
        $name = 'pid_1234_luid_0x00000000_0x0000d1a5_phys_0_eng_0_engtype_3D'
        $name -match 'luid_(0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+)' | Should -BeTrue
        ConvertTo-PCDoctorGpuLuidKey $Matches[1] | Should -Be '0x00000000_0x0000D1A5'
        ConvertTo-PCDoctorGpuLuidKey '0x0_0xD1A5' | Should -Be '0x00000000_0x0000D1A5'
        ConvertTo-PCDoctorGpuLuidKey 'gpu' | Should -BeNullOrEmpty
    }
    It 'keeps real readings and drops 0 and over 150 C' {
        $reading = ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = 0; TemperatureDeciC = 655; FanRpm = 1450 })
        $reading.key | Should -Be '0x00000000_0x00000001'
        $reading.temperature_c | Should -Be 65.5
        $reading.fan_rpm | Should -Be 1450
        $empty = ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = 0; TemperatureDeciC = 0; FanRpm = 0 })
        $empty.temperature_c | Should -BeNullOrEmpty
        $empty.fan_rpm | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = 0; TemperatureDeciC = 1501; FanRpm = 0 })).temperature_c | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = 0; TemperatureDeciC = 1500; FanRpm = 0 })).temperature_c | Should -Be 150
        (ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = 0; TemperatureDeciC = 4294967295; FanRpm = 0 })).temperature_c | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorGpuPerfReading ([pscustomobject]@{ LuidHigh = 0; LuidLow = 1; Status = -1073741823; TemperatureDeciC = 600; FanRpm = 900 })).temperature_c | Should -BeNullOrEmpty
    }
    It 'finds the busiest adapter, and none on a tie' {
        Select-PCDoctorBusiestGpuKey @{ '0x00000000_0x0000d1a5' = 80.0; '0x00000000_0x0000E001' = 3.0 } | Should -Be '0x00000000_0x0000D1A5'
        Select-PCDoctorBusiestGpuKey @{ '0x00000000_0x0000D1A5' = 0.0; '0x00000000_0x0000E001' = 0.0 } | Should -BeNullOrEmpty
        Select-PCDoctorBusiestGpuKey @{ 'gpu' = 50.0 } | Should -BeNullOrEmpty
        Select-PCDoctorBusiestGpuKey @{} | Should -BeNullOrEmpty
    }
    It 'takes the busiest adapter, else the only one with a temperature' {
        $igpu = [ordered]@{ key = '0x00000000_0x0000E001'; temperature_c = 48.0; fan_rpm = $null }
        $dgpu = [ordered]@{ key = '0x00000000_0x0000D1A5'; temperature_c = 71.0; fan_rpm = 1800.0 }
        $basic = [ordered]@{ key = '0x00000000_0x0000F00F'; temperature_c = $null; fan_rpm = $null }
        (Select-PCDoctorGpuPerfReading -Readings @($igpu, $dgpu, $basic) -BusiestKey '0x00000000_0x0000D1A5').temperature_c | Should -Be 71
        (Select-PCDoctorGpuPerfReading -Readings @($igpu, $dgpu, $basic) -BusiestKey '0x00000000_0x0000E001').temperature_c | Should -Be 48
        Select-PCDoctorGpuPerfReading -Readings @($igpu, $dgpu, $basic) -BusiestKey $null | Should -BeNullOrEmpty
        (Select-PCDoctorGpuPerfReading -Readings @($dgpu, $basic) -BusiestKey $null).temperature_c | Should -Be 71
        (Select-PCDoctorGpuPerfReading -Readings @($dgpu, $basic) -BusiestKey '0x00000000_0x00000BAD').temperature_c | Should -Be 71
        # The busy adapter gives nothing: another card's temperature would be the wrong GPU.
        Select-PCDoctorGpuPerfReading -Readings @($dgpu, $basic) -BusiestKey '0x00000000_0x0000F00F' | Should -BeNullOrEmpty
        Select-PCDoctorGpuPerfReading -Readings @() -BusiestKey $null | Should -BeNullOrEmpty
    }
    It 'compiles its C# and never throws' {
        InModuleScope PCDoctorCollector {
            if (-not ('PCDoctorGpuPerf' -as [type])) { Add-Type -TypeDefinition $script:GpuPerfSource -ErrorAction Stop }
            'PCDoctorGpuPerf' -as [type] | Should -Not -BeNullOrEmpty
        }
        { Get-PCDoctorGpuPerf } | Should -Not -Throw
        foreach ($reading in @(Get-PCDoctorGpuPerf)) {
            if ($null -ne $reading.temperature_c) { $reading.temperature_c | Should -BeLessOrEqual 150 }
        }
    }
}

Describe 'Get-PCDoctorDeviceProblems' {
    It 'keeps names only for hardware classes' {
        Mock -ModuleName PCDoctorCollector Get-CimInstance {
            @(
                [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 3070'; PNPClass = 'Display'; ConfigManagerErrorCode = 43 },
                [pscustomobject]@{ Name = "Sam's headphones"; PNPClass = 'Bluetooth'; ConfigManagerErrorCode = 10 },
                [pscustomobject]@{ Name = 'Unknown device'; PNPClass = $null; ConfigManagerErrorCode = 28 }
            )
        }
        $found = Get-PCDoctorDeviceProblems
        @($found).Count | Should -Be 3
        $found[0].name | Should -Be 'NVIDIA GeForce RTX 3070'
        $found[0].problem_code | Should -Be 43
        $found[1].name | Should -BeNullOrEmpty
        $found[1].class | Should -Be 'Bluetooth'
        $found[2].name | Should -BeNullOrEmpty
        (ConvertTo-Json -InputObject $found -Depth 4) | Should -Not -Match 'Sam'
    }

    It 'is an empty list with no problems and $null when it cannot read' {
        Mock -ModuleName PCDoctorCollector Get-CimInstance { }
        $none = Get-PCDoctorDeviceProblems
        , $none | Should -BeOfType [array]
        @($none).Count | Should -Be 0
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'WMI is broken' }
        Get-PCDoctorDeviceProblems | Should -BeNullOrEmpty
    }
}

Describe 'Get-PCDoctorPageFile' {
    It 'counts the page files and adds up their size, without their paths' {
        Mock -ModuleName PCDoctorCollector Get-CimInstance {
            @(
                [pscustomobject]@{ Name = 'C:\pagefile.sys'; AllocatedBaseSize = 4096 },
                [pscustomobject]@{ Name = 'D:\pagefile.sys'; AllocatedBaseSize = 2048 }
            )
        }
        $page = Get-PCDoctorPageFile -ComputerSystem ([pscustomobject]@{ AutomaticManagedPagefile = $false })
        $page.files | Should -Be 2
        $page.total_mb | Should -Be 6144
        $page.automatic | Should -BeFalse
        (ConvertTo-Json -InputObject $page) | Should -Not -Match 'pagefile'
    }

    It 'reports no page file, and $null when it cannot read' {
        Mock -ModuleName PCDoctorCollector Get-CimInstance { }
        $none = Get-PCDoctorPageFile -ComputerSystem $null
        $none.files | Should -Be 0
        $none.total_mb | Should -BeNullOrEmpty
        $none.automatic | Should -BeNullOrEmpty
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'WMI is broken' }
        Get-PCDoctorPageFile -ComputerSystem $null | Should -BeNullOrEmpty
    }
}

Describe 'Get-PCDoctorRestartPending' {
    It 'is true when either key is there, false when neither, $null when the registry fails' {
        Mock -ModuleName PCDoctorCollector Test-Path { $LiteralPath -like '*RebootPending' }
        Get-PCDoctorRestartPending | Should -BeTrue
        Mock -ModuleName PCDoctorCollector Test-Path { $false }
        Get-PCDoctorRestartPending | Should -BeFalse
        Mock -ModuleName PCDoctorCollector Test-Path { throw 'registry unavailable' }
        Get-PCDoctorRestartPending | Should -BeNullOrEmpty
    }
}

Describe 'Repair safety: firmware and Secure Boot' {
    It 'names the firmware type' {
        ConvertTo-PCDoctorFirmwareName 1 | Should -Be 'legacy'
        ConvertTo-PCDoctorFirmwareName 2 | Should -Be 'uefi'
        ConvertTo-PCDoctorFirmwareName 0 | Should -BeNullOrEmpty
        ConvertTo-PCDoctorFirmwareName $null | Should -BeNullOrEmpty
    }

    It 'reads Secure Boot from the registry, off on legacy BIOS, $null when unreadable' {
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { [pscustomobject]@{ UEFISecureBootEnabled = 1 } }
        Get-PCDoctorSecureBoot -Firmware 'uefi' | Should -BeTrue
        Get-PCDoctorSecureBoot -Firmware 'legacy' | Should -BeFalse
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { [pscustomobject]@{ UEFISecureBootEnabled = 0 } }
        Get-PCDoctorSecureBoot -Firmware 'uefi' | Should -BeFalse
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { throw 'no such key' }
        Get-PCDoctorSecureBoot -Firmware 'uefi' | Should -BeNullOrEmpty
    }
}

Describe 'Repair safety: BitLocker' {
    It 'reads a drive from Win32_EncryptableVolume without its volume ID' {
        $volume = [pscustomobject]@{ DriveLetter = 'c:'; ProtectionStatus = 1; VolumeType = 0; DeviceID = '\\?\Volume{1234}\'; PersistentVolumeID = '{abcd}' }
        $drive = ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 1 -Percent 100
        $drive.drive | Should -Be 'C:'
        $drive.system | Should -BeTrue
        $drive.encrypted | Should -BeTrue
        $drive.protection | Should -Be 'on'
        $drive.conversion | Should -Be 'encrypted'
        $drive.percent_encrypted | Should -Be 100
        (ConvertTo-Json -InputObject $drive) | Should -Not -Match 'Volume\{|abcd'
    }

    It 'tells suspended, off, locked and in-progress apart' {
        $volume = [pscustomobject]@{ DriveLetter = 'D:'; ProtectionStatus = 0; VolumeType = 1 }
        $suspended = ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 1 -Percent $null
        $suspended.protection | Should -Be 'suspended'
        $suspended.system | Should -BeFalse
        (ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 0 -Percent 0).protection | Should -Be 'off'
        (ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 0 -Percent 0).encrypted | Should -BeFalse
        $encrypting = ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 2 -Percent 40
        $encrypting.conversion | Should -Be 'encrypting'
        $encrypting.encrypted | Should -BeTrue
        $locked = [pscustomobject]@{ DriveLetter = 'E:'; ProtectionStatus = 2; VolumeType = 1 }
        (ConvertTo-PCDoctorBitLockerDrive -Volume $locked -ConversionStatus $null -Percent $null).protection | Should -Be 'locked'
        (ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 9 -Percent 250).percent_encrypted | Should -BeNullOrEmpty
    }

    It 'counts a locked drive as encrypted when its conversion state cannot be read' {
        # Windows cannot read how far a locked data drive is encrypted; it
        # still needs its recovery key, so it must not drop out as unknown.
        $locked = [pscustomobject]@{ DriveLetter = 'E:'; ProtectionStatus = 2; VolumeType = 1 }
        $drive = ConvertTo-PCDoctorBitLockerDrive -Volume $locked -ConversionStatus $null -Percent $null
        $drive.encrypted | Should -BeTrue
        $drive.protection | Should -Be 'locked'
        $drive.conversion | Should -BeNullOrEmpty
        $lines = Format-PCDoctorSafetyLines -Safety ([ordered]@{ bitlocker = [ordered]@{ source = 'wmi'; drives = @($drive) } })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match 'BitLocker is on for E:\.'
    }

    It 'skips a volume without a drive letter' {
        $volume = [pscustomobject]@{ DriveLetter = $null; ProtectionStatus = 1; VolumeType = 1 }
        ConvertTo-PCDoctorBitLockerDrive -Volume $volume -ConversionStatus 1 -Percent 100 | Should -BeNullOrEmpty
    }

    It 'maps Explorer''s BitLocker property, unknown values to $null rather than off' {
        (ConvertFrom-PCDoctorBitLockerShellValue -Value 1 -Drive 'C:').protection | Should -Be 'on'
        (ConvertFrom-PCDoctorBitLockerShellValue -Value 2 -Drive 'C:').encrypted | Should -BeFalse
        (ConvertFrom-PCDoctorBitLockerShellValue -Value 5 -Drive 'C:').protection | Should -Be 'suspended'
        (ConvertFrom-PCDoctorBitLockerShellValue -Value 6 -Drive 'C:').protection | Should -Be 'locked'
        (ConvertFrom-PCDoctorBitLockerShellValue -Value 8 -Drive 'C:').encrypted | Should -BeTrue
        $unknown = ConvertFrom-PCDoctorBitLockerShellValue -Value $null -Drive 'd:'
        $unknown.drive | Should -Be 'D:'
        $unknown.encrypted | Should -BeNullOrEmpty
        $unknown.protection | Should -BeNullOrEmpty
        ConvertFrom-PCDoctorBitLockerShellValue -Value 1 -Drive 'C:\Users' | Should -BeNullOrEmpty
    }

    It 'lists fixed drives from WMI, leaves removable ones out, and falls back when WMI is refused' {
        Mock -ModuleName PCDoctorCollector Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0; ConversionStatus = 1; EncryptionPercentage = 100 } }
        Mock -ModuleName PCDoctorCollector Get-CimInstance {
            @(
                [pscustomobject]@{ DriveLetter = 'C:'; ProtectionStatus = 1; VolumeType = 0; ConversionStatus = 1 },
                [pscustomobject]@{ DriveLetter = 'F:'; ProtectionStatus = 1; VolumeType = 2; ConversionStatus = 1 }
            )
        } -ParameterFilter { $Namespace -like '*MicrosoftVolumeEncryption' }
        $result = Get-PCDoctorBitLocker
        $result.source | Should -Be 'wmi'
        @($result.drives).Count | Should -Be 1
        $result.drives[0].drive | Should -Be 'C:'
        $result.drives[0].protection | Should -Be 'on'
        # A mock with a filter is tried before one without, and the last one
        # defined first: this one must have a filter to replace the one above.
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'Access denied' } -ParameterFilter { $true }
        Get-PCDoctorBitLocker | Should -BeNullOrEmpty
    }
}

Describe 'Repair safety: TPM' {
    It 'finds the version in either way Windows writes it' {
        ConvertTo-PCDoctorTpmVersion '2.0, 0, 1.38' | Should -Be '2.0'
        ConvertTo-PCDoctorTpmVersion '1.2, 2, 3' | Should -Be '1.2'
        ConvertTo-PCDoctorTpmVersion 'Trusted Platform Module 2.0' | Should -Be '2.0'
        ConvertTo-PCDoctorTpmVersion 'something 12.05' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorTpmVersion $null | Should -BeNullOrEmpty
    }

    It 'is ready only when on, activated and owned' {
        $ready = ConvertTo-PCDoctorTpm -Tpm ([pscustomobject]@{ IsEnabled_InitialValue = $true; IsActivated_InitialValue = $true; IsOwned_InitialValue = $true; SpecVersion = '2.0, 0, 1.59' })
        $ready.present | Should -BeTrue
        $ready.ready | Should -BeTrue
        $ready.version | Should -Be '2.0'
        $off = ConvertTo-PCDoctorTpm -Tpm ([pscustomobject]@{ IsEnabled_InitialValue = $false; IsActivated_InitialValue = $true; IsOwned_InitialValue = $true; SpecVersion = '2.0, 0, 1.59' })
        $off.ready | Should -BeFalse
        $none = ConvertTo-PCDoctorTpm -Tpm $null
        $none.present | Should -BeFalse
    }

    It 'falls back to Device Manager without administrator rights' {
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'Access denied' } -ParameterFilter { $Namespace -like '*MicrosoftTpm' }
        Mock -ModuleName PCDoctorCollector Get-CimInstance { @([pscustomobject]@{ Name = 'Trusted Platform Module 2.0' }) } -ParameterFilter { $ClassName -eq 'Win32_PnPEntity' }
        $tpm = Get-PCDoctorTpm
        $tpm.present | Should -BeTrue
        $tpm.ready | Should -BeNullOrEmpty
        $tpm.version | Should -Be '2.0'
        $tpm.source | Should -Be 'devices'
    }
}

Describe 'Repair safety: activation' {
    It 'names the licence status and keeps no key' {
        $licensed = ConvertTo-PCDoctorActivation -LicenseStatus 1 -GraceMinutes 0 -Edition 'Professional'
        $licensed.status | Should -Be 'licensed'
        $licensed.license_status | Should -Be 1
        $licensed.grace_days | Should -BeNullOrEmpty
        $licensed.edition | Should -Be 'Professional'
        $grace = ConvertTo-PCDoctorActivation -LicenseStatus 3 -GraceMinutes 43200 -Edition $null
        $grace.status | Should -Be 'grace'
        $grace.grace_days | Should -Be 30
        (ConvertTo-PCDoctorActivation -LicenseStatus 5 -GraceMinutes 0 -Edition 'Core').status | Should -Be 'notification'
        (ConvertTo-PCDoctorActivation -LicenseStatus 0 -GraceMinutes 0 -Edition 'Core').status | Should -Be 'unlicensed'
        (ConvertTo-PCDoctorActivation -LicenseStatus 4 -GraceMinutes 0 -Edition 'Core').status | Should -Be 'non_genuine'
        $unknown = ConvertTo-PCDoctorActivation -LicenseStatus 'abc' -GraceMinutes 'x' -Edition ''
        $unknown.status | Should -BeNullOrEmpty
        $unknown.license_status | Should -BeNullOrEmpty
        $unknown.edition | Should -BeNullOrEmpty
    }

    It 'asks only for the status and the grace period' {
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { [pscustomobject]@{ EditionID = 'Professional' } }
        Mock -ModuleName PCDoctorCollector Get-CimInstance { @([pscustomobject]@{ LicenseStatus = 1; GracePeriodRemaining = 0 }) }
        $result = Get-PCDoctorActivation
        $result.status | Should -Be 'licensed'
        Should -Invoke -ModuleName PCDoctorCollector Get-CimInstance -ParameterFilter {
            (@($Property) -join ',') -eq 'LicenseStatus,GracePeriodRemaining'
        }
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'timed out' }
        (Get-PCDoctorActivation).status | Should -BeNullOrEmpty
    }
}

Describe 'Repair safety: System Restore and the Windows drive' {
    It 'reads WMI dates with their offset' {
        $time = ConvertFrom-PCDoctorWmiDate '20261210143005.123456-060'
        $time.ToString('yyyy-MM-ddTHH:mm:ss') | Should -Be '2026-12-10T15:30:05'
        $time.Kind | Should -Be 'Utc'
        (ConvertFrom-PCDoctorWmiDate '20261210143005.000000+000').Hour | Should -Be 14
        ConvertFrom-PCDoctorWmiDate 'yesterday' | Should -BeNullOrEmpty
        ConvertFrom-PCDoctorWmiDate '20261399143005.000000+000' | Should -BeNullOrEmpty
        ConvertFrom-PCDoctorWmiDate $null | Should -BeNullOrEmpty
    }

    It 'counts restore points and dates the newest, without their descriptions' {
        $points = @(
            [pscustomobject]@{ CreationTime = '20261201100000.000000+000'; Description = 'Installed Example' },
            [pscustomobject]@{ CreationTime = '20261211100000.000000+000'; Description = 'Windows Update' }
        )
        $now = [datetime]::SpecifyKind([datetime]'2026-12-16T10:00:00', 'Utc')
        $read = ConvertTo-PCDoctorRestorePoints -Points $points -Now $now
        $read.restore_points | Should -Be 2
        $read.newest_restore_point | Should -Be '2026-12-11T10:00:00Z'
        $read.newest_age_days | Should -Be 5
        (ConvertTo-Json -InputObject $read) | Should -Not -Match 'Example|Update'
        $empty = ConvertTo-PCDoctorRestorePoints -Points @() -Now $now
        $empty.restore_points | Should -Be 0
        $empty.newest_age_days | Should -BeNullOrEmpty
    }

    It 'says on or off from the flag and the policy, points only when they can be read' {
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { [pscustomobject]@{ RPSessionInterval = 1 } } -ParameterFilter { $Name -eq 'RPSessionInterval' }
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { throw 'no policy' } -ParameterFilter { $Name -eq 'DisableSR' }
        Mock -ModuleName PCDoctorCollector Get-CimInstance { throw 'Access denied' }
        $restore = Get-PCDoctorSystemRestore
        $restore.enabled | Should -BeTrue
        $restore.points_read | Should -BeFalse
        $restore.restore_points | Should -BeNullOrEmpty
        Mock -ModuleName PCDoctorCollector Get-ItemProperty { [pscustomobject]@{ DisableSR = 1 } } -ParameterFilter { $Name -eq 'DisableSR' }
        (Get-PCDoctorSystemRestore).enabled | Should -BeFalse
    }
}

Describe 'Repair safety: console lines' {
    It 'names encrypted drives and a Windows that is not activated' {
        $safety = [ordered]@{
            bitlocker  = [ordered]@{ source = 'wmi'; drives = @(
                    [ordered]@{ drive = 'C:'; encrypted = $true; protection = 'on' },
                    [ordered]@{ drive = 'D:'; encrypted = $false; protection = 'off' }
                ) }
            activation = [ordered]@{ status = 'notification' }
        }
        $lines = Format-PCDoctorSafetyLines -Safety $safety
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match 'BitLocker is on for C:\.'
        $lines[1] | Should -Match 'not activated'
        (Format-PCDoctorSafetyLines -Safety $null).Count | Should -Be 0
        $quiet = [ordered]@{ bitlocker = $null; activation = [ordered]@{ status = 'licensed' } }
        (Format-PCDoctorSafetyLines -Safety $quiet).Count | Should -Be 0
    }
}

Describe 'Reading this PC' {
    It 'reads specs without names or serial numbers' {
        $specs = Get-PCDoctorSpecs
        $specs.cpu.Count | Should -BeGreaterThan 0
        $specs.cpu[0].name | Should -Not -BeNullOrEmpty
        $specs.memory.total_bytes | Should -BeGreaterThan 0
        foreach ($module in @($specs.memory.modules)) { $module.Contains('bank') | Should -BeTrue }
        $specs.system.type | Should -BeIn @('desktop', 'laptop', 'server')
        , $specs.device_problems | Should -BeOfType [array]
        $specs.page_file.Contains('files') | Should -BeTrue
        $specs.restart_pending | Should -BeOfType [bool]
        foreach ($device in @($specs.device_problems)) { $device.problem_code | Should -Not -Be 0 }
        $json = ConvertTo-Json -InputObject $specs -Depth 8
        $json | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME))
        $json | Should -Not -Match '(?i)serial'
    }

    It 'reads the repair safety facts without keys or names' {
        $safety = Get-PCDoctorSafety
        $safety.elevated | Should -BeOfType [bool]
        $safety.Contains('bitlocker') | Should -BeTrue
        $safety.Contains('activation') | Should -BeTrue
        $safety.firmware | Should -BeIn @('uefi', 'legacy', $null)
        $safety.system_restore.Contains('enabled') | Should -BeTrue
        $safety.system_drive.free_bytes | Should -BeGreaterThan 0
        $json = ConvertTo-Json -InputObject $safety -Depth 8
        $json | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME))
        $json | Should -Not -Match '\d{6}-\d{6}-\d{6}'
        $json | Should -Not -Match '(?i)recovery|product_?key|volume\{'
    }

    It 'reads events and disks in the documented shape' {
        $events = Get-PCDoctorEvents -Days 30
        $events.window_days | Should -Be 30
        , $events.events | Should -BeOfType [array]
        $disks = Get-PCDoctorDisks
        @($disks.physical_disks).Count | Should -BeGreaterThan 0
        foreach ($disk in @($disks.physical_disks)) { $disk.Contains('number') | Should -BeTrue }
        @($disks.volumes | Where-Object { $_.is_system }).Count | Should -Be 1
        # The Windows drive names the disk that holds it, and that disk is listed.
        $system = @($disks.volumes | Where-Object { $_.is_system })[0]
        ($null -ne $system.disk_number) | Should -BeTrue -Because 'C: is on a plain partition here'
        @($disks.physical_disks | ForEach-Object { $_.number }) | Should -Contain $system.disk_number
        (ConvertTo-Json -InputObject $disks -Depth 8) | Should -Not -Match '(?i)serial'
    }

    It 'summarises events for the console' {
        $document = @{ events = @(
                @{ provider = 'Microsoft-Windows-WHEA-Logger'; id = 18; message = ''; data = @{} }
                @{ provider = 'Microsoft-Windows-Kernel-Power'; id = 41; message = ''; data = @{} }
                @{ provider = 'Microsoft-Windows-WER-SystemErrorReporting'; id = 1001; message = ''; data = @{ param1 = '0x00000124 (0x0, 0x1, 0x2, 0x3)' } }
                @{ provider = 'disk'; id = 153; message = ''; data = @{} }
            )
        }
        $summary = Get-PCDoctorEventSummary -EventDocument $document
        $summary.whea_errors | Should -Be 1
        $summary.unexpected_shutdowns | Should -Be 1
        $summary.blue_screens | Should -Be 1
        $summary.stop_codes | Should -Be @('0x00000124')
        $summary.disk_errors | Should -Be 1
    }

    It 'reads a Windows sensor sample with a CPU load and RAM use' {
        $sample = Get-PCDoctorWindowsSample
        $sample['cpu_load_pct'] | Should -Not -BeNullOrEmpty
        $sample['ram_used_pct'] | Should -BeGreaterThan 0
        $sample['ram_used_pct'] | Should -BeLessOrEqual 100
    }

    It 'finds no LibreHardwareMonitor where none is running' {
        Get-PCDoctorLhmSensors -Url 'http://localhost:59999' -TimeoutSec 1 | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-PCDoctorOverhead' {
    It 'turns CPU seconds into percent of one core and of the whole CPU' {
        $e = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 1.0 -EndCpuSeconds 4.0 -Seconds 60 -ProcessorCount 4 -PeakWorkingSetBytes (50MB)
        $e.cpu_seconds | Should -Be 3
        $e.avg_core_pct | Should -Be 5
        $e.avg_total_pct | Should -Be 1.25
        $e.peak_working_set_mb | Should -Be 50
    }
    It 'gives zero percent for zero seconds and no memory when unreadable' {
        $e = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 0 -EndCpuSeconds 2 -Seconds 0 -ProcessorCount 4 -PeakWorkingSetBytes $null
        $e.avg_core_pct | Should -Be 0
        $e.avg_total_pct | Should -Be 0
        $e.peak_working_set_mb | Should -BeNullOrEmpty
    }
    It 'returns nothing for a process that was not there' {
        ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 0 -EndCpuSeconds $null -Seconds 10 -ProcessorCount 4 | Should -BeNullOrEmpty
    }
    It 'adds the processes that exist and leaves missing ones null' {
        $c = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 0 -EndCpuSeconds 1 -Seconds 10 -ProcessorCount 4 -PeakWorkingSetBytes 1MB
        $p = ConvertTo-PCDoctorOverheadEntry -StartCpuSeconds 0 -EndCpuSeconds 2 -Seconds 10 -ProcessorCount 4 -PeakWorkingSetBytes 1MB
        $o = ConvertTo-PCDoctorOverhead -Seconds 10 -ProcessorCount 4 -Collector $c -PresentMon $p -TemperatureReader $null
        $o.logical_processors | Should -Be 4
        $o.temperature_reader | Should -BeNullOrEmpty
        $o.total_avg_total_pct | Should -Be 7.5
    }
    It 'reads the current process without throwing and survives null' {
        (Get-PCDoctorProcessUsage -Process ([System.Diagnostics.Process]::GetCurrentProcess())).CpuSeconds | Should -BeGreaterOrEqual 0
        Get-PCDoctorProcessUsage -Process $null | Should -BeNullOrEmpty
    }
}

Describe 'Downloads try again in <File>' -ForEach @(
    @{ File = 'Get-Tools.ps1' }
    @{ File = 'Get-TemperatureTools.ps1' }
    @{ File = 'tests/Probe-CpuTemperature.ps1' }
) {
    BeforeAll {
        # These scripts run as soon as they are loaded, so only their download
        # functions are taken out of them and defined here.
        $path = Join-Path (Join-Path $PSScriptRoot '..') $File
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $names = @('Get-DownloadRetryDelay', 'Get-DownloadErrorStatus', 'Test-RetryableDownloadError', 'Invoke-DownloadWithRetry')
        $found = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $names -contains $node.Name }, $false))
        $found.Count | Should -Be $names.Count
        . ([scriptblock]::Create(($found | ForEach-Object { $_.Extent.Text }) -join "`n"))
    }
    It 'waits about 2, 5 and 10 seconds between 4 tries' {
        (Get-DownloadRetryDelay) -join ',' | Should -Be '2,5,10'
    }
    It "tries again after GitHub's expired link (618), in both shells' wording" {
        $v5 = [System.Net.WebException]::new('The remote server returned an error: (618) jwt:expired.')
        Get-DownloadErrorStatus $v5 | Should -Be 618
        Test-RetryableDownloadError $v5 | Should -BeTrue
        $v7 = [System.InvalidOperationException]::new('Response status code does not indicate success: 618 (jwt:expired).')
        Get-DownloadErrorStatus $v7 | Should -Be 618
        Test-RetryableDownloadError $v7 | Should -BeTrue
    }
    It 'tries again after 503 and 429' {
        $unavailable = [pscustomobject]@{ Message = 'failed'; Response = [pscustomobject]@{ StatusCode = 503 }; InnerException = $null }
        Get-DownloadErrorStatus $unavailable | Should -Be 503
        Test-RetryableDownloadError $unavailable | Should -BeTrue
        Test-RetryableDownloadError ([System.Net.WebException]::new('The remote server returned an error: (429) Too Many Requests.')) | Should -BeTrue
        Test-RetryableDownloadError ([pscustomobject]@{ Message = 'x'; StatusCode = 408 }) | Should -BeTrue
    }
    It 'does not try again after 404 or 403' {
        Test-RetryableDownloadError ([System.Net.WebException]::new('The remote server returned an error: (404) Not Found.')) | Should -BeFalse
        $forbidden = [pscustomobject]@{ Message = 'failed'; Response = [pscustomobject]@{ StatusCode = 403 }; InnerException = $null }
        Test-RetryableDownloadError $forbidden | Should -BeFalse
    }
    It 'tries again when there was no connection or it timed out, not after other errors' {
        Test-RetryableDownloadError ([System.Net.WebException]::new('Unable to connect to the remote server')) | Should -BeTrue
        Test-RetryableDownloadError ([System.Exception]::new('outer', [System.TimeoutException]::new('The operation has timed out.'))) | Should -BeTrue
        Get-DownloadErrorStatus ([System.TimeoutException]::new('The operation has timed out.')) | Should -Be 0
        Test-RetryableDownloadError ([System.InvalidOperationException]::new('something else')) | Should -BeFalse
    }
    It 'reads the code from an error record too' {
        $record = [System.Management.Automation.ErrorRecord]::new([System.Net.WebException]::new('The remote server returned an error: (502) Bad Gateway.'), 'x', 'NotSpecified', $null)
        Get-DownloadErrorStatus $record | Should -Be 502
    }
    It 'asks for the same URL again after a 618, deletes the part file, and then keeps the file' {
        $out = Join-Path $TestDrive 'file.download'
        $script:calls = [System.Collections.Generic.List[string]]::new()
        Mock Start-Sleep { }
        Mock Write-Host { }
        Mock Invoke-WebRequest {
            $script:calls.Add($Uri)
            Set-Content -LiteralPath $OutFile -Value 'part'
            if ($script:calls.Count -lt 3) { throw [System.Net.WebException]::new('The remote server returned an error: (618) jwt:expired.') }
            Set-Content -LiteralPath $OutFile -Value 'whole'
        }
        Invoke-DownloadWithRetry -Url 'https://github.com/x/y/releases/download/v1/a.exe' -OutFile $out -TimeoutSec 5
        $script:calls.Count | Should -Be 3
        $script:calls | Select-Object -Unique | Should -Be 'https://github.com/x/y/releases/download/v1/a.exe'
        Get-Content -LiteralPath $out | Should -Be 'whole'
        Should -Invoke Start-Sleep -Times 2 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -eq 'Download failed (618 jwt:expired) - trying again in 5 s (attempt 3 of 4)' }
    }
    It 'stops after 4 tries of a server error, leaving no part file' {
        $out = Join-Path $TestDrive 'busy.download'
        Mock Start-Sleep { }
        Mock Write-Host { }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'part'; throw [System.Net.WebException]::new('The remote server returned an error: (503) Server Unavailable.') }
        { Invoke-DownloadWithRetry -Url 'https://example.invalid/a' -OutFile $out -TimeoutSec 5 } | Should -Throw '*(503)*'
        Should -Invoke Invoke-WebRequest -Times 4 -Exactly
        Should -Invoke Start-Sleep -Times 3 -Exactly
        Test-Path -LiteralPath $out | Should -BeFalse
    }
    It 'stops at once after a 404, leaving no part file' {
        $out = Join-Path $TestDrive 'gone.download'
        Mock Start-Sleep { }
        Mock Write-Host { }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'part'; throw [System.Net.WebException]::new('The remote server returned an error: (404) Not Found.') }
        { Invoke-DownloadWithRetry -Url 'https://example.invalid/a' -OutFile $out -TimeoutSec 5 } | Should -Throw '*(404)*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0 -Exactly
        Test-Path -LiteralPath $out | Should -BeFalse
    }
}

Describe 'A PresentMon file without the program column' {
    It 'is not kept, since it would hold every program on screen' {
        # It used to be copied whole (security audit, 2026-12-10).
        $raw = Join-Path $TestDrive 'odd.csv'
        Set-Content -LiteralPath $raw -Value @('Process,PID,MsBetweenPresents', 'Game.exe,20,7.1', 'chat.exe,30,16.6') -Encoding ASCII
        $out = Join-Path $TestDrive 'odd-kept.csv'
        $result = Select-PCDoctorPresentMonRows -Path $raw -Destination $out
        $result.unknown_layout | Should -BeTrue
        $result.frames | Should -Be 0
        Test-Path -LiteralPath $out | Should -BeFalse
    }
}
