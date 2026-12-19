# Pester 5 tests for the startup programs and background load reading
# (PCDoctorStartup.psm1). Run on Windows:
#   Invoke-Pester collector/tests
# The parsing (command lines, folder kinds, Task Manager's on/off bytes, the
# busiest programs from two readings) is tested on sample values; one test
# reads this PC and checks the shape and that no folder path or user name
# gets into the result.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorStartup.psm1') -Force -DisableNameChecking

    $script:Folders = @{
        Windows         = 'C:\Windows'
        ProgramFiles    = 'C:\Program Files'
        ProgramFilesX86 = 'C:\Program Files (x86)'
        ProgramData     = 'C:\ProgramData'
        UserProfile     = 'C:\Users\Sam Example'
        Temp            = 'C:\Users\Sam Example\AppData\Local\Temp\'
    }
}

Describe 'Get-PCDoctorStartupCommandFile' {
    It 'reads a quoted path and drops the arguments' {
        Get-PCDoctorStartupCommandFile -CommandLine '"C:\Program Files\Contoso\Tray Helper.exe" /background --x' | Should -Be 'C:\Program Files\Contoso\Tray Helper.exe'
    }

    It 'reads an unquoted path with spaces up to the program' {
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Program Files\Contoso\helper.exe -silent' | Should -Be 'C:\Program Files\Contoso\helper.exe'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Tools\run.bat' | Should -Be 'C:\Tools\run.bat'
    }

    It 'takes the DLL that rundll32 runs, with or without quotes and switches' {
        Get-PCDoctorStartupCommandFile -CommandLine 'rundll32.exe C:\Program Files\Contoso\hook.dll,Start' | Should -Be 'C:\Program Files\Contoso\hook.dll'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Windows\System32\rundll32.exe "C:\Contoso Apps\x.dll",Run' | Should -Be 'C:\Contoso Apps\x.dll'
        Get-PCDoctorStartupCommandFile -CommandLine 'regsvr32.exe /s C:\x\y.dll' | Should -Be 'C:\x\y.dll'
    }

    It 'expands environment variables and keeps a bare name as it is' {
        Get-PCDoctorStartupCommandFile -CommandLine '%windir%\system32\ctfmon.exe' | Should -Be (Join-Path ([Environment]::ExpandEnvironmentVariables('%windir%')) 'system32\ctfmon.exe')
        Get-PCDoctorStartupCommandFile -CommandLine 'ctfmon.exe' | Should -Be 'ctfmon.exe'
        Get-PCDoctorStartupCommandFile -CommandLine '\??\C:\Contoso\svc.exe' | Should -Be 'C:\Contoso\svc.exe'
    }

    It 'keeps an unquoted path with spaces and no known extension whole, never cut to the user folder' {
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Users\Sam Example\scripts\backup.ahk' | Should -Be 'C:\Users\Sam Example\scripts\backup.ahk'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Users\Sam Example\AppData\Local\Contoso\Update --processStart contoso.exe' | Should -Be 'C:\Users\Sam Example\AppData\Local\Contoso\Update'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Users\Sam Example\Tools\pythonw C:\x\y.py' | Should -Be 'C:\Users\Sam Example\Tools\pythonw'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\Tools\app /config C:\y\z.ini' | Should -Be 'C:\Tools\app'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\OneDrive - Contoso\Tools\t.exe /q' | Should -Be 'C:\OneDrive - Contoso\Tools\t.exe'
        Get-PCDoctorStartupCommandFile -CommandLine 'C:\x\app.exe --run C:\y\other.exe' | Should -Be 'C:\x\app.exe'
        $item = ConvertTo-PCDoctorStartupItem -Name 'Backup' -Source 'run' -Scope 'user' -Path (Get-PCDoctorStartupCommandFile -CommandLine 'C:\Users\Sam Example\scripts\backup.ahk') -Enabled $true -Folders $script:Folders
        $item.file | Should -Be 'backup.ahk'
        $item.folder | Should -Be 'user_folder'
    }

    It 'gives $null for an empty command' {
        Get-PCDoctorStartupCommandFile -CommandLine '' | Should -BeNullOrEmpty
        Get-PCDoctorStartupCommandFile -CommandLine '   ' | Should -BeNullOrEmpty
    }
}

Describe 'Get-PCDoctorStartupFolderKind' {
    It 'names the kind of folder, never the path' {
        Get-PCDoctorStartupFolderKind -Path 'C:\Users\Sam Example\AppData\Local\Temp\is-ABC.tmp\setup.exe' -Folders $script:Folders | Should -Be 'temp'
        Get-PCDoctorStartupFolderKind -Path 'C:\Users\Other\AppData\Local\Temp\x.exe' -Folders $script:Folders | Should -Be 'temp'
        Get-PCDoctorStartupFolderKind -Path 'C:\Windows\Temp\x.exe' -Folders $script:Folders | Should -Be 'temp'
        Get-PCDoctorStartupFolderKind -Path 'C:\Windows\System32\ctfmon.exe' -Folders $script:Folders | Should -Be 'windows'
        Get-PCDoctorStartupFolderKind -Path 'C:\Program Files (x86)\Contoso\a.exe' -Folders $script:Folders | Should -Be 'program_files'
        Get-PCDoctorStartupFolderKind -Path 'C:\ProgramData\Contoso\a.exe' -Folders $script:Folders | Should -Be 'programdata'
        Get-PCDoctorStartupFolderKind -Path 'C:\Users\Sam Example\AppData\Roaming\Contoso\a.exe' -Folders $script:Folders | Should -Be 'appdata'
        Get-PCDoctorStartupFolderKind -Path 'C:\Users\Sam Example\Downloads\a.exe' -Folders $script:Folders | Should -Be 'user_folder'
        Get-PCDoctorStartupFolderKind -Path 'E:\Games\a.exe' -Folders $script:Folders | Should -Be 'other'
        Get-PCDoctorStartupFolderKind -Path 'a.exe' -Folders $script:Folders | Should -Be 'unknown'
        Get-PCDoctorStartupFolderKind -Path $null | Should -Be 'unknown'
    }

    It 'works without the PC folders' {
        Get-PCDoctorStartupFolderKind -Path 'c:/program files/contoso/a.exe' | Should -Be 'program_files'
        Get-PCDoctorStartupFolderKind -Path 'C:\Users\x\AppData\Local\Contoso\a.exe' | Should -Be 'appdata'
    }
}

Describe 'Test-PCDoctorStartupApproved' {
    It 'reads Task Manager on and off bytes' {
        Test-PCDoctorStartupApproved -Data ([byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) | Should -BeTrue
        Test-PCDoctorStartupApproved -Data ([byte[]](6, 0, 0, 0)) | Should -BeTrue
        Test-PCDoctorStartupApproved -Data ([byte[]](3, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8)) | Should -BeFalse
        Test-PCDoctorStartupApproved -Data ([byte[]](7, 0)) | Should -BeFalse
    }

    It 'gives $null when there is nothing to read' {
        Test-PCDoctorStartupApproved -Data $null | Should -BeNullOrEmpty
        Test-PCDoctorStartupApproved -Data ([byte[]]@()) | Should -BeNullOrEmpty
        Test-PCDoctorStartupApproved -Data 'text' | Should -BeNullOrEmpty
    }
}

Describe 'Publisher helpers' {
    It 'takes the organisation from a certificate subject, else the common name' {
        Get-PCDoctorStartupPublisherFromSubject -Subject 'CN=Contoso Ltd, O=Contoso Software Ltd, L=Town, C=US' | Should -Be 'Contoso Software Ltd'
        Get-PCDoctorStartupPublisherFromSubject -Subject 'CN=Fabrikam' | Should -Be 'Fabrikam'
        Get-PCDoctorStartupPublisherFromSubject -Subject '' | Should -BeNullOrEmpty
    }

    It 'knows Microsoft and nothing that only starts like it' {
        Test-PCDoctorStartupMicrosoft -Publisher 'Microsoft Corporation' | Should -BeTrue
        Test-PCDoctorStartupMicrosoft -Publisher 'Microsoft Windows' | Should -BeTrue
        Test-PCDoctorStartupMicrosoft -Publisher 'Microsofty Tools' | Should -BeFalse
        Test-PCDoctorStartupMicrosoft -Publisher $null | Should -BeFalse
    }
}

Describe 'ConvertTo-PCDoctorStartupText' {
    It 'removes account SIDs, control characters and the user name' {
        $text = ConvertTo-PCDoctorStartupText -Text "Updater Task-S-1-5-21-1111111111-2222222222-3333333333-1001`t"
        $text | Should -Be 'Updater Task-<sid>'
        if ($env:USERNAME -and $env:USERNAME.Length -ge 3) {
            ConvertTo-PCDoctorStartupText -Text ("Backup for " + $env:USERNAME) | Should -Not -Match ([regex]::Escape($env:USERNAME))
        }
        ConvertTo-PCDoctorStartupText -Text '   ' | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorStartupText -Text ('x' * 300) -MaxLength 80).Length | Should -Be 80
    }
}

Describe 'ConvertTo-PCDoctorStartupItem' {
    It 'keeps the file name and folder kind, never the folder' {
        $facts = [ordered]@{ found = $true; publisher = 'Contoso Ltd'; signature = 'none'; microsoft = $false }
        $item = ConvertTo-PCDoctorStartupItem -Name 'Contoso Helper' -Source 'run' -Scope 'user' -Path 'C:\Users\Sam Example\AppData\Local\Temp\x1\helper.exe' -Enabled $true -Facts $facts -Folders $script:Folders
        $item.name | Should -Be 'Contoso Helper'
        $item.file | Should -Be 'helper.exe'
        $item.folder | Should -Be 'temp'
        $item.enabled | Should -BeTrue
        $item.found | Should -BeTrue
        $item.signature | Should -Be 'none'
        $item.microsoft | Should -BeFalse
        (ConvertTo-Json -InputObject $item -Compress) | Should -Not -Match 'Sam Example'
    }

    It 'leaves on/off and found $null when they are not known' {
        $item = ConvertTo-PCDoctorStartupItem -Name 'x' -Source 'task' -Scope 'machine' -Path $null -Enabled $null
        $item.enabled | Should -BeNullOrEmpty
        $item.found | Should -BeNullOrEmpty
        $item.file | Should -BeNullOrEmpty
        $item.folder | Should -Be 'unknown'
    }
}

Describe 'Startup file checks' {
    It 'finds a program named without .exe, as Windows does' {
        $exe = Join-Path $TestDrive 'Tray Helper.exe'
        Set-Content -LiteralPath $exe -Value 'x'
        Resolve-PCDoctorStartupPath -Path (Join-Path $TestDrive 'Tray Helper') | Should -Be $exe
        Resolve-PCDoctorStartupPath -Path (Join-Path $TestDrive 'missing') | Should -Be (Join-Path $TestDrive 'missing')
    }

    It 'does not look at a file on a network share' {
        Mock -ModuleName PCDoctorStartup Get-Item { throw 'not expected' }
        Mock -ModuleName PCDoctorStartup Get-AuthenticodeSignature { throw 'not expected' }
        $facts = Get-PCDoctorStartupFileFacts -Path '\\fileserver\tools\agent.exe'
        $facts.found | Should -BeNullOrEmpty
        $facts.signature | Should -BeNullOrEmpty
        Should -Invoke -ModuleName PCDoctorStartup Get-Item -Times 0 -Exactly
        Should -Invoke -ModuleName PCDoctorStartup Get-AuthenticodeSignature -Times 0 -Exactly
    }
}

Describe 'Select-PCDoctorStartupPublisher' {
    It 'prefers the file''s company name, and uses the signer only without one' {
        # Realtek's and AMD's driver-store helpers are signed by Microsoft's
        # hardware compatibility signer and showed "Microsoft Corporation".
        Select-PCDoctorStartupPublisher -Company 'Realtek Semiconductor' -Signer 'Microsoft Corporation' | Should -Be 'Realtek Semiconductor'
        Select-PCDoctorStartupPublisher -Company 'Advanced Micro Devices, Inc.' -Signer 'Microsoft Corporation' | Should -Be 'Advanced Micro Devices, Inc.'
        Select-PCDoctorStartupPublisher -Company '' -Signer 'Contoso Ltd' | Should -Be 'Contoso Ltd'
        Select-PCDoctorStartupPublisher -Company '  ' -Signer $null | Should -BeNullOrEmpty
        Select-PCDoctorStartupPublisher -Company 'Contoso Ltd' -Signer $null | Should -Be 'Contoso Ltd'
        Select-PCDoctorStartupPublisher -Company 'Microsoft Corporation' -Signer 'Microsoft Corporation' | Should -Be 'Microsoft Corporation'
    }

    It 'does not take a claim to be Microsoft over a valid signature from someone else' {
        Select-PCDoctorStartupPublisher -Company 'Microsoft Corporation' -Signer 'Contoso Ltd' | Should -Be 'Contoso Ltd'
    }

    It 'names a driver-store helper by its company and does not call it Microsoft''s' {
        InModuleScope PCDoctorStartup { $script:StartupFileCache = @{}; $script:StartupSignatureChecks = 0 }
        Mock -ModuleName PCDoctorStartup Get-Item {
            [pscustomobject]@{ PSIsContainer = $false; VersionInfo = [pscustomobject]@{ CompanyName = 'Realtek Semiconductor' } }
        }
        Mock -ModuleName PCDoctorStartup Get-AuthenticodeSignature {
            [pscustomobject]@{
                Status            = 'Valid'
                SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Windows Hardware Compatibility Publisher, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' }
            }
        }
        $facts = Get-PCDoctorStartupFileFacts -Path 'C:\Windows\System32\DriverStore\FileRepository\realtek_test.inf_amd64_0\RtkAudUService64.exe'
        $facts.found | Should -BeTrue
        $facts.publisher | Should -Be 'Realtek Semiconductor'
        $facts.signature | Should -Be 'valid'
        $facts.microsoft | Should -BeFalse
    }
}

Describe 'Test-PCDoctorStartupTaskTrigger' {
    It 'counts sign-in and start-up triggers that are on' {
        Test-PCDoctorStartupTaskTrigger -Triggers @([pscustomobject]@{ CimClassName = 'MSFT_TaskLogonTrigger'; Enabled = $true }) | Should -BeTrue
        Test-PCDoctorStartupTaskTrigger -Triggers @([pscustomobject]@{ CimClassName = 'MSFT_TaskDailyTrigger'; Enabled = $true }, [pscustomobject]@{ CimClassName = 'MSFT_TaskBootTrigger'; Enabled = $true }) | Should -BeTrue
        Test-PCDoctorStartupTaskTrigger -Triggers @([pscustomobject]@{ CimClassName = 'MSFT_TaskLogonTrigger'; Enabled = $false }) | Should -BeFalse
        Test-PCDoctorStartupTaskTrigger -Triggers @([pscustomobject]@{ CimClassName = 'MSFT_TaskDailyTrigger'; Enabled = $true }) | Should -BeFalse
        Test-PCDoctorStartupTaskTrigger -Triggers @() | Should -BeFalse
    }
}

Describe 'Measure-PCDoctorBusyProcesses' {
    It 'adds up copies of a program and ranks by CPU, then memory' {
        $before = @(
            [pscustomobject]@{ Id = 10; Name = 'chrome'; CpuSeconds = 1.0; WorkingSetBytes = 0 },
            [pscustomobject]@{ Id = 11; Name = 'chrome'; CpuSeconds = 2.0; WorkingSetBytes = 0 },
            [pscustomobject]@{ Id = 20; Name = 'Updater'; CpuSeconds = 5.0; WorkingSetBytes = 0 },
            [pscustomobject]@{ Id = 30; Name = 'powershell'; CpuSeconds = 0.0; WorkingSetBytes = 0 }
        )
        $after = @(
            [pscustomobject]@{ Id = 0; Name = 'Idle'; CpuSeconds = 99.0; WorkingSetBytes = 8KB },
            [pscustomobject]@{ Id = 10; Name = 'chrome'; CpuSeconds = 1.5; WorkingSetBytes = 300MB },
            [pscustomobject]@{ Id = 11; Name = 'chrome'; CpuSeconds = 2.5; WorkingSetBytes = 200MB },
            [pscustomobject]@{ Id = 20; Name = 'Updater'; CpuSeconds = 7.0; WorkingSetBytes = 20MB },
            [pscustomobject]@{ Id = 30; Name = 'powershell'; CpuSeconds = 3.0; WorkingSetBytes = 90MB },
            [pscustomobject]@{ Id = 40; Name = 'protected'; CpuSeconds = $null; WorkingSetBytes = 1GB },
            [pscustomobject]@{ Id = 50; Name = 'newcomer'; CpuSeconds = 0.1; WorkingSetBytes = 1MB }
        )
        $result = Measure-PCDoctorBusyProcesses -Before $before -After $after -Seconds 1.0 -Processors 4 -ExcludeIds @(30) -Top 10
        $result.process_count | Should -Be 5
        $result.logical_processors | Should -Be 4
        $top = @($result.top)
        $top[0].name | Should -Be 'Updater'
        $top[0].cpu_pct | Should -Be 50
        $chrome = @($top | Where-Object { $_.name -eq 'chrome' })[0]
        $chrome.instances | Should -Be 2
        $chrome.cpu_pct | Should -Be 25
        $chrome.memory_mb | Should -Be 500
        $protected = @($top | Where-Object { $_.name -eq 'protected' })[0]
        $protected.cpu_pct | Should -BeNullOrEmpty
        $protected.memory_mb | Should -Be 1024
        @($top | Where-Object { $_.name -in @('Idle', 'powershell') }).Count | Should -Be 0
        # A process started between the readings has no CPU figure of its own yet.
        @($top | Where-Object { $_.name -eq 'newcomer' })[0].cpu_pct | Should -BeNullOrEmpty
    }

    It 'keeps the top few by CPU and by memory, each program once' {
        $before = New-Object System.Collections.Generic.List[object]
        $after = New-Object System.Collections.Generic.List[object]
        for ($i = 1; $i -le 30; $i++) {
            $before.Add([pscustomobject]@{ Id = $i; Name = "p$i"; CpuSeconds = 0.0; WorkingSetBytes = 0 })
            $after.Add([pscustomobject]@{ Id = $i; Name = "p$i"; CpuSeconds = [double]($i / 100); WorkingSetBytes = [int64](31 - $i) * 1MB })
        }
        $result = Measure-PCDoctorBusyProcesses -Before $before.ToArray() -After $after.ToArray() -Seconds 1.0 -Processors 1 -Top 3
        $names = @($result.top | ForEach-Object { $_.name })
        $names.Count | Should -Be 6
        $names[0] | Should -Be 'p30'
        $names | Should -Contain 'p1'
    }

    It 'gives an empty list for no processes' {
        $result = Measure-PCDoctorBusyProcesses -Before @() -After @() -Seconds 0 -Processors 0
        @($result.top).Count | Should -Be 0
        $result.process_count | Should -Be 0
    }
}

Describe 'Reading this PC' {
    It 'lists startup items and the busiest programs without paths or the user name' {
        $startup = Get-PCDoctorStartup
        $startup.Contains('items') | Should -BeTrue
        , $startup.items | Should -BeOfType [array]
        $startup.processes.logical_processors | Should -BeGreaterThan 0
        @($startup.processes.top).Count | Should -BeGreaterThan 0
        foreach ($item in @($startup.items)) {
            $item.source | Should -BeIn @('run', 'run_once', 'startup_folder', 'task', 'service')
            $item.folder | Should -BeIn @('temp', 'windows', 'program_files', 'programdata', 'appdata', 'user_folder', 'other', 'unknown')
            if ($item.file) { $item.file | Should -Not -Match '[\\/]' }
        }
        $json = ConvertTo-Json -InputObject $startup -Depth 8
        $json | Should -Not -Match '(?i)[a-z]:\\\\'
        if ($env:USERNAME -and $env:USERNAME.Length -ge 3) { $json | Should -Not -Match ('(?i)\b' + [regex]::Escape($env:USERNAME) + '\b') }
        if ($env:COMPUTERNAME) { $json | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME)) }
    }
}
