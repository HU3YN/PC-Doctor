# Pester 5 tests for the optional event log features: events_all.json
# (-AllEvents) and the .evtx export (-ExportEventLogs, -EventLogsOnly, the
# PC Doctor window's "Save event logs"). Run on Windows:
#   Invoke-Pester collector/tests
# They need no admin rights: wevtutil and Get-WinEvent are mocked.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking

    function New-Record([string]$Time, [string]$Log, [string]$Provider, [int]$Id, [int]$Level, [string]$Message) {
        [pscustomobject]@{
            TimeCreated  = [datetime]$Time
            LogName      = $Log
            ProviderName = $Provider
            Id           = $Id
            Level        = $Level
            Message      = $Message
        }
    }
}

Describe 'ConvertTo-PCDoctorAllEvent' {
    It 'keeps time, log, provider, id, level and the scrubbed message, nothing else' {
        $record = New-Record '2026-12-01T10:00:00Z' 'Application' 'Application Error' 1000 2 'Faulting application path: C:\Users\John Smith\AppData\Local\Game\game.exe'
        $record | Add-Member -MemberType NoteProperty -Name UserId -Value 'S-1-5-21-1-2-3-1001'
        $converted = ConvertTo-PCDoctorAllEvent $record
        @($converted.Keys) -join ',' | Should -Be 'time,log,provider,id,level,message'
        $converted.time | Should -Be '2026-12-01T10:00:00Z'
        $converted.level | Should -Be 'Error'
        $converted.id | Should -Be 1000
        $converted.message | Should -Be 'Faulting application path: <path>'
        (ConvertTo-Json -InputObject $converted) | Should -Not -Match 'John|S-1-5-21'
    }

    It 'cuts a long message' {
        $record = New-Record '2026-12-01T10:00:00Z' 'System' 'disk' 7 2 ('x' * 5000)
        (ConvertTo-PCDoctorAllEvent $record).message.Length | Should -Be 600
    }

    It 'scrubs the computer and user name' {
        $text = "The service on $env:COMPUTERNAME for $env:USERNAME stopped."
        $record = New-Record '2026-12-01T10:00:00Z' 'System' 'Service Control Manager' 7031 2 $text
        $message = (ConvertTo-PCDoctorAllEvent $record).message
        if ($env:COMPUTERNAME.Length -ge 3) { $message | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME)) }
        if ($env:USERNAME.Length -ge 3) { $message | Should -Not -Match ('\b' + [regex]::Escape($env:USERNAME) + '\b') }
    }
}

Describe 'Protect-PCDoctorEventMessage' {
    # Application log messages name accounts, mail addresses, network
    # addresses and web links, which the hardware event scrubber left alone.
    It 'removes mail addresses, web link paths and SIDs' {
        $text = 'Sync failed for john.smith@contoso.com at https://contoso-my.sharepoint.com/personal/john_smith/Documents?id=1 for S-1-5-21-1004336348-1177238915-682003330-1001.'
        $clean = Protect-PCDoctorEventMessage -Text $text
        $clean | Should -Be 'Sync failed for <email> at https://contoso-my.sharepoint.com/<path> for <sid>.'
        Protect-PCDoctorEventMessage -Text 'Run as S-1-5-18.' | Should -Be 'Run as S-1-5-18.'
    }

    It 'removes IPv4 and IPv6 addresses but keeps clock times and version numbers' {
        $clean = Protect-PCDoctorEventMessage -Text 'Logon from 192.168.1.23 and fe80::1c2b:3d4e%12 at 10:30:45, module version: 1.2.3.4, build 10.0.19041.3636.'
        $clean | Should -Be 'Logon from <ip> and <ip> at 10:30:45, module version: 1.2.3.4, build 10.0.19041.3636.'
        Protect-PCDoctorEventMessage -Text 'ftp://user:secret@10.1.2.3:21/x' | Should -Be 'ftp://<ip>/<path>'
    }

    It 'removes the name in DOMAIN\name but keeps Windows accounts and registry keys' {
        $clean = Protect-PCDoctorEventMessage -Text 'Account CONTOSO\alice, NT AUTHORITY\SYSTEM, Window Manager\DWM-1, HKLM\SOFTWARE, HKEY_LOCAL_MACHINE\SYSTEM, Microsoft.NET\Framework64\v4.0.'
        $clean | Should -Be 'Account CONTOSO\<user>, NT AUTHORITY\SYSTEM, Window Manager\DWM-1, HKLM\SOFTWARE, HKEY_LOCAL_MACHINE\SYSTEM, Microsoft.NET\Framework64\v4.0.'
    }

    It 'names no other account on this PC' {
        if ($env:COMPUTERNAME.Length -ge 3) {
            $clean = Protect-PCDoctorEventMessage -Text "Profile of $env:COMPUTERNAME\otherperson was loaded."
            $clean | Should -Be 'Profile of <computer>\<user> was loaded.'
        }
    }

    It 'scrubs the whole message before it is cut, so no half address is left' {
        $text = ('x' * 590) + ' bob.jones@example.org'
        $clean = Protect-PCDoctorEventMessage -Text $text -MaxLength 600
        $clean | Should -Not -Match 'bob'
        $clean.Length | Should -BeLessOrEqual 600
    }

    It 'is what events_all.json keeps' {
        $record = New-Record '2026-12-01T10:00:00Z' 'Application' 'Outlook' 63 3 'Mailbox carol@example.net from 10.0.0.7'
        (ConvertTo-PCDoctorAllEvent $record).message | Should -Be 'Mailbox <email> from <ip>'
    }
}

Describe 'Select-PCDoctorNewestEvents' {
    It 'keeps the newest first, up to the count' {
        $events = foreach ($day in 1..5) { [ordered]@{ time = ('2026-12-0{0}T00:00:00Z' -f $day); message = 'm' } }
        $kept = Select-PCDoctorNewestEvents -Events @($events) -MaxEvents 3
        @($kept.events).Count | Should -Be 3
        $kept.events[0].time | Should -Be '2026-12-05T00:00:00Z'
        $kept.events[2].time | Should -Be '2026-12-03T00:00:00Z'
        $kept.dropped | Should -Be 2
    }

    It 'stops before the byte limit' {
        $events = foreach ($day in 1..9) { [ordered]@{ time = ('2026-12-0{0}T00:00:00Z' -f $day); message = ('y' * 1000) } }
        $kept = Select-PCDoctorNewestEvents -Events @($events) -MaxEvents 100 -MaxBytes 3500
        @($kept.events).Count | Should -Be 3
        $json = ConvertTo-Json -InputObject @($kept.events) -Compress -Depth 3
        [System.Text.Encoding]::UTF8.GetByteCount($json) | Should -BeLessOrEqual 3500
    }

    It 'is empty for no events' {
        $kept = Select-PCDoctorNewestEvents -Events @() -MaxEvents 10
        @($kept.events).Count | Should -Be 0
        $kept.dropped | Should -Be 0
    }
}

Describe 'Get-PCDoctorAllEvents' {
    It 'reads System, Application and Setup at Critical, Error and Warning only, never Security' {
        Mock -ModuleName PCDoctorCollector Get-WinEvent {
            if ($FilterHashtable.LogName -eq 'Setup') { throw [System.Exception]::new('No events were found that match the specified selection criteria.') }
            [pscustomobject]@{ TimeCreated = [datetime]'2026-12-01T10:00:00Z'; LogName = $FilterHashtable.LogName; ProviderName = 'Provider'; Id = 1; Level = 2; Message = 'text' }
        }
        $document = Get-PCDoctorAllEvents -Days 30
        @($document.events).Count | Should -Be 2
        @($document.errors).Count | Should -Be 0
        $document.window_days | Should -Be 30
        $document.truncated | Should -BeFalse
        Should -Invoke -ModuleName PCDoctorCollector Get-WinEvent -Times 3 -Exactly
        Should -Invoke -ModuleName PCDoctorCollector Get-WinEvent -Times 0 -ParameterFilter { $FilterHashtable.LogName -eq 'Security' }
        Should -Invoke -ModuleName PCDoctorCollector Get-WinEvent -Times 3 -ParameterFilter { (@($FilterHashtable.Level) -join ',') -eq '1,2,3' }
    }

    It 'keeps the newest across the logs, says it was cut, and reports a real read error' {
        Mock -ModuleName PCDoctorCollector Get-WinEvent {
            if ($FilterHashtable.LogName -eq 'Setup') { throw [System.UnauthorizedAccessException]::new('Attempted to perform an unauthorized operation.') }
            $offset = $(if ($FilterHashtable.LogName -eq 'System') { 0 } else { 30 })
            foreach ($minute in 1..3) {
                [pscustomobject]@{ TimeCreated = [datetime]('2026-12-01T10:{0:00}:00Z' -f ($minute + $offset)); LogName = $FilterHashtable.LogName; ProviderName = 'P'; Id = $minute; Level = 3; Message = 'w' }
            }
        }
        $document = Get-PCDoctorAllEvents -Days 7 -MaxEvents 3
        @($document.events).Count | Should -Be 3
        @($document.events | ForEach-Object { $_.log } | Select-Object -Unique) | Should -Be @('Application')
        $document.truncated | Should -BeTrue
        @($document.errors).Count | Should -Be 1
        $document.errors[0] | Should -Match 'Setup'
    }
}

Describe 'Event log export (.evtx)' {
    It 'names the folder after the time' {
        Get-PCDoctorEventLogFolderName -Started ([datetime]'2026-12-15 09:05:07') | Should -Be 'PCDoctor-eventlogs-20261215-090507'
    }

    It 'asks wevtutil for the last days, or the whole log' {
        $days = Get-PCDoctorEventLogExportArguments -Log 'System' -File 'C:\out\System.evtx' -Days 30
        $days[0..3] -join '|' | Should -Be 'epl|System|C:\out\System.evtx|/ow:true'
        $days[4] | Should -Be '/q:*[System[TimeCreated[timediff(@SystemTime)<=2592000000]]]'
        $days[4] | Should -Not -Match '\s'
        $whole = Get-PCDoctorEventLogExportArguments -Log 'Setup' -File 'C:\out\Setup.evtx' -WholeLog
        @($whole).Count | Should -Be 4
    }

    It 'opens only a plain absolute folder' {
        Get-PCDoctorOpenFolderArguments -Path 'C:\PC Doctor\runs\PCDoctor-eventlogs-1' | Should -Be '"C:\PC Doctor\runs\PCDoctor-eventlogs-1"'
        Get-PCDoctorOpenFolderArguments -Path 'runs\x' | Should -BeNullOrEmpty
        Get-PCDoctorOpenFolderArguments -Path 'C:\a" /select,"C:\evil' | Should -BeNullOrEmpty
        Get-PCDoctorOpenFolderArguments -Path '' | Should -BeNullOrEmpty
    }

    It 'saves each log with a README, reports a log that failed, and never the Security log' {
        Mock -ModuleName PCDoctorCollector Invoke-PCDoctorWevtutil {
            if ($ArgumentList[1] -eq 'Setup') { return [ordered]@{ exit_code = 5; output = 'Failed to export log Setup. Access is denied.' } }
            Set-Content -LiteralPath $ArgumentList[2] -Value 'evtx'
            return [ordered]@{ exit_code = 0; output = '' }
        }
        $folder = Join-Path $TestDrive 'PCDoctor-eventlogs-1'
        $results = Export-PCDoctorEventLogs -Folder $folder -Days 30
        @($results).Count | Should -Be 3
        @($results | Where-Object { $_.saved } | ForEach-Object { $_.log }) -join ',' | Should -Be 'System,Application'
        ($results | Where-Object { $_.log -eq 'Setup' }).error | Should -Match 'Access is denied'
        Test-Path (Join-Path $folder 'System.evtx') | Should -BeTrue
        Get-Content -LiteralPath (Join-Path $folder 'README.txt') -Raw | Should -Match 'never uploads them'
        Should -Invoke -ModuleName PCDoctorCollector Invoke-PCDoctorWevtutil -Times 0 -ParameterFilter { $ArgumentList[1] -eq 'Security' }
    }

    It 'refuses a folder that is already there' {
        $folder = Join-Path $TestDrive 'there'
        $null = New-Item -ItemType Directory -Path $folder
        Mock -ModuleName PCDoctorCollector Invoke-PCDoctorWevtutil { [ordered]@{ exit_code = 0; output = '' } }
        { Export-PCDoctorEventLogs -Folder $folder } | Should -Throw
        Should -Invoke -ModuleName PCDoctorCollector Invoke-PCDoctorWevtutil -Times 0
    }

    It 'says where the files are and opens the folder only when asked' {
        Mock -ModuleName PCDoctorCollector Invoke-PCDoctorWevtutil {
            Set-Content -LiteralPath $ArgumentList[2] -Value 'evtx'
            [ordered]@{ exit_code = 0; output = '' }
        }
        Mock -ModuleName PCDoctorCollector Write-Host { }
        Mock -ModuleName PCDoctorCollector Start-Process { }
        $out = Join-Path $TestDrive 'runs'
        $folder = Save-PCDoctorEventLogs -OutputDir $out -Days 30 -Started ([datetime]'2026-12-15 09:05:07')
        $folder | Should -Be (Join-Path $out 'PCDoctor-eventlogs-20261215-090507')
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 0
        $null = Save-PCDoctorEventLogs -OutputDir $out -Days 30 -Started ([datetime]'2026-12-15 09:06:07') -Open
        Should -Invoke -ModuleName PCDoctorCollector Start-Process -Times 1 -ParameterFilter { $FilePath -like '*explorer.exe' }
        Should -Invoke -ModuleName PCDoctorCollector Write-Host -ParameterFilter { $Object -match 'never puts them in the run zip' }
    }
}
