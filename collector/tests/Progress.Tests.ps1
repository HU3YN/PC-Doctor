# Pester 5 tests for the progress file and the stop file the PC Doctor
# window uses to run the tests with a hidden window (-ProgressJson and
# -StopFile; PCDoctorCollector.psm1 "progress for the PC Doctor app").
# Run on Windows:
#   Invoke-Pester collector/tests

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking

    function Read-ProgressFile {
        param([string]$Path)
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    }

    function Test-NoPersonalText {
        # The progress file never holds this PC's or this user's name, or a
        # folder path.
        param([string]$Text)
        if ($env:USERNAME -and $env:USERNAME.Length -ge 3) { $Text | Should -Not -Match ([regex]::Escape($env:USERNAME)) }
        if ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 3) { $Text | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME)) }
        $Text | Should -Not -Match '[A-Za-z]:\\\\'
    }
}

Describe 'ConvertTo-PCDoctorProgressNumber' {
    It 'rounds finite numbers and drops everything else' {
        ConvertTo-PCDoctorProgressNumber -Value 42.678 -Digits 1 | Should -Be 42.7
        ConvertTo-PCDoctorProgressNumber -Value 7 | Should -Be 7
        ConvertTo-PCDoctorProgressNumber -Value $null | Should -BeNullOrEmpty
        ConvertTo-PCDoctorProgressNumber -Value ([double]::NaN) | Should -BeNullOrEmpty
        ConvertTo-PCDoctorProgressNumber -Value ([double]::PositiveInfinity) | Should -BeNullOrEmpty
        ConvertTo-PCDoctorProgressNumber -Value '12' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorProgressNumber -Value $true | Should -BeNullOrEmpty
    }

    It 'gives an Int64 with -Whole' {
        $value = ConvertTo-PCDoctorProgressNumber -Value 1234.6 -Whole
        $value | Should -Be 1235
        $value | Should -BeOfType [long]
        ConvertTo-PCDoctorProgressNumber -Value 1e19 -Whole | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-PCDoctorProgressDocument' {
    It 'has the fields in the agreed order and clamps the numbers' {
        $document = ConvertTo-PCDoctorProgressDocument -Kind 'disk' -Phase 'Writing the test file' -Percent 142.3 -ElapsedSeconds 12.7 `
            -RemainingSeconds (-5) -Live ([ordered]@{ test = 'prepare' })
        ($document.Keys -join ',') | Should -Be 'v,kind,phase,percent,elapsed_s,remaining_s,live,done'
        $document.v | Should -Be 1
        $document.kind | Should -Be 'disk'
        $document.percent | Should -Be 100
        $document.elapsed_s | Should -Be 13
        $document.remaining_s | Should -Be 0
        $document.done | Should -BeFalse
        $document.live.test | Should -Be 'prepare'
    }

    It 'writes null for an unknown percent and time left, and {} for no live numbers' {
        $json = ConvertTo-Json -InputObject (ConvertTo-PCDoctorProgressDocument -Kind 'cpu' -Phase 'monitoring') -Depth 6 -Compress
        $json | Should -Match '"percent":null'
        $json | Should -Match '"remaining_s":null'
        $json | Should -Match '"live":\{\}'
        $json | Should -Match '"done":false'
    }

    It 'adds outcome, message and the zip''s file name only when done' {
        $document = ConvertTo-PCDoctorProgressDocument -Kind 'network' -Phase 'Finished' -Percent 100 -Done -Outcome 'stopped' `
            -Message 'Stopped.' -Zip 'C:\Users\Someone\PC Doctor\runs\PCDoctor-nettest-20261220-101500.zip'
        ($document.Keys -join ',') | Should -Be 'v,kind,phase,percent,elapsed_s,remaining_s,live,done,outcome,message,zip'
        $document.done | Should -BeTrue
        $document.outcome | Should -Be 'stopped'
        $document.message | Should -Be 'Stopped.'
        $document.zip | Should -Be 'PCDoctor-nettest-20261220-101500.zip'
    }

    It 'refuses a zip name that is not a PC Doctor run, and an unknown outcome' {
        $document = ConvertTo-PCDoctorProgressDocument -Kind 'check' -Done -Outcome 'great' -Zip 'C:\temp\something else.zip'
        $document.zip | Should -BeNullOrEmpty
        $document.outcome | Should -Be 'error'
        (ConvertTo-PCDoctorProgressDocument -Kind 'check' -Done).zip | Should -BeNullOrEmpty
    }

    It 'scrubs paths, names and control characters from the text' {
        $escape = [string][char]27
        $document = ConvertTo-PCDoctorProgressDocument -Kind 'memory' -Phase ('Testing' + $escape + '[2J now') -Done -Outcome 'error' `
            -Message 'Could not write C:\Users\Someone\AppData\Local\Temp\x.txt'
        $document.phase.Contains($escape) | Should -BeFalse
        $document.phase | Should -Match '^Testing'
        $document.message | Should -Not -Match 'Someone'
        $document.message | Should -Match '<path>'
    }
}

Describe 'Write-PCDoctorFileAtomic' {
    It 'writes UTF-8 without a byte-order mark and leaves no .tmp file' {
        $path = Join-Path $TestDrive 'atomic.json'
        Write-PCDoctorFileAtomic -Path $path -Text '{"a":"e'' 1"}' | Should -BeTrue
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be ([byte][char]'{')
        Test-Path -LiteralPath ($path + '.tmp') | Should -BeFalse
    }

    It 'replaces a file that is already there, and a .tmp file left by a run that was cut short' {
        $path = Join-Path $TestDrive 'replace.json'
        Set-Content -LiteralPath $path -Value 'old'
        Set-Content -LiteralPath ($path + '.tmp') -Value 'leftover'
        Write-PCDoctorFileAtomic -Path $path -Text 'new' | Should -BeTrue
        [System.IO.File]::ReadAllText($path) | Should -Be 'new'
        Test-Path -LiteralPath ($path + '.tmp') | Should -BeFalse
    }

    It 'writes nothing over a folder' {
        $path = Join-Path $TestDrive 'a-folder'
        New-Item -ItemType Directory -Path $path | Out-Null
        Write-PCDoctorFileAtomic -Path $path -Text 'x' | Should -BeFalse
        Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
    }
}

Describe 'The progress writer' {
    It 'is $null without either file, and the other functions then do nothing' {
        $writer = New-PCDoctorProgressWriter -Path '' -StopFile '' -Kind 'disk'
        $writer | Should -BeNullOrEmpty
        { Write-PCDoctorProgress -Writer $writer -Phase 'x' -Force } | Should -Not -Throw
        { Complete-PCDoctorProgress -Writer $writer -Outcome 'ok' } | Should -Not -Throw
        Test-PCDoctorStopRequested -Writer $writer | Should -BeFalse
    }

    It 'refuses a kind outside the list' {
        { New-PCDoctorProgressWriter -Path (Join-Path $TestDrive 'p.json') -Kind 'gpu' } | Should -Throw
    }

    It 'writes at most about once a second unless forced' {
        $path = Join-Path $TestDrive 'throttle.json'
        $writer = New-PCDoctorProgressWriter -Path $path -Kind 'cpu'
        Write-PCDoctorProgress -Writer $writer -Phase 'one' -Force
        Write-PCDoctorProgress -Writer $writer -Phase 'two'
        (Read-ProgressFile $path).phase | Should -Be 'one'
        Write-PCDoctorProgress -Writer $writer -Phase 'three' -Force
        (Read-ProgressFile $path).phase | Should -Be 'three'
        $writer.LastWrite = -10.0
        Write-PCDoctorProgress -Writer $writer -Phase 'four'
        (Read-ProgressFile $path).phase | Should -Be 'four'
    }

    It 'ends with done, the outcome, the message and the zip name, and writes nothing after that' {
        $path = Join-Path $TestDrive 'final.json'
        $writer = New-PCDoctorProgressWriter -Path $path -Kind 'memory'
        $live = ConvertTo-PCDoctorMemoryProgressLive -Pass 0 -Passes 1 -Pattern 'checkerboard' -GigabytesPerSecond 9.84 -BytesTested 8GB -Errors 0
        Write-PCDoctorProgress -Writer $writer -Phase 'Testing the memory' -Percent 40 -RemainingSeconds 100 -Live $live -Force
        Complete-PCDoctorProgress -Writer $writer -Outcome 'ok' -Message 'No memory errors found.' -ZipPath (Join-Path $TestDrive 'PCDoctor-memtest-20261220-101500.zip')
        Write-PCDoctorProgress -Writer $writer -Phase 'late' -Force
        $text = [System.IO.File]::ReadAllText($path)
        Test-NoPersonalText $text
        $final = $text | ConvertFrom-Json
        $final.done | Should -BeTrue
        $final.outcome | Should -Be 'ok'
        $final.phase | Should -Be 'Finished'
        $final.percent | Should -Be 100
        $final.remaining_s | Should -Be 0
        $final.message | Should -Be 'No memory errors found.'
        $final.zip | Should -Be 'PCDoctor-memtest-20261220-101500.zip'
        $final.live.pattern | Should -Be 'checkerboard'
        $final.live.gb_tested | Should -Be 8
    }

    It 'keeps the percent and leaves the time left empty when stopped' {
        $path = Join-Path $TestDrive 'stopped.json'
        $writer = New-PCDoctorProgressWriter -Path $path -Kind 'network'
        Write-PCDoctorProgress -Writer $writer -Phase 'Pinging' -Percent 30 -RemainingSeconds 80 -Force
        Complete-PCDoctorProgress -Writer $writer -Outcome 'stopped' -Message 'Stopped before the end, as asked.'
        $final = Read-ProgressFile $path
        $final.outcome | Should -Be 'stopped'
        $final.phase | Should -Be 'Stopped'
        $final.percent | Should -Be 30
        $final.remaining_s | Should -BeNullOrEmpty
        $final.zip | Should -BeNullOrEmpty
    }
}

Describe 'The stop file' {
    It 'is seen once it exists, and only then' {
        $stop = Join-Path $TestDrive 'stop'
        $writer = New-PCDoctorProgressWriter -StopFile $stop -Kind 'disk'
        $writer | Should -Not -BeNullOrEmpty
        Test-PCDoctorStopRequested -Writer $writer | Should -BeFalse
        Set-Content -LiteralPath $stop -Value 'stop'
        Test-PCDoctorStopRequested -Writer $writer | Should -BeTrue
    }

    It 'works without a progress file' {
        $writer = New-PCDoctorProgressWriter -StopFile (Join-Path $TestDrive 'stop2') -Kind 'cpu'
        { Write-PCDoctorProgress -Writer $writer -Phase 'x' -Force } | Should -Not -Throw
        { Complete-PCDoctorProgress -Writer $writer } | Should -Not -Throw
    }
}

Describe 'Live numbers per kind' {
    It 'check: only the known steps' {
        (ConvertTo-PCDoctorCheckProgressLive -Step 'events').step | Should -Be 'events'
        (ConvertTo-PCDoctorCheckProgressLive -Step 'upload').step | Should -Be 'upload'
        (ConvertTo-PCDoctorCheckProgressLive -Step 'C:\Users').step | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorCheckProgressLive).step | Should -BeNullOrEmpty
    }

    It 'cpu: the load test''s figures and the CPU sensors' {
        $status = [pscustomobject]@{ Seconds = 10.0; Units = [long[]](1000, 2000); Errors = [long[]](0, 3); Load = 'vector' }
        $sample = @{ cpu_temp_c = 81.26; cpu_power_w = 142.04; cpu_clock_mhz = 4650.4; gpu_temp_c = 60 }
        $live = ConvertTo-PCDoctorCpuProgressLive -Status $status -Sample $sample
        ($live.Keys -join ',') | Should -Be 'threads,units_per_s,errors,cpu_temp_c,cpu_power_w,cpu_clock_mhz,load'
        $live.threads | Should -Be 2
        $live.units_per_s | Should -Be 300
        $live.errors | Should -Be 3
        $live.cpu_temp_c | Should -Be 81.3
        $live.cpu_power_w | Should -Be 142
        $live.cpu_clock_mhz | Should -Be 4650
        $live.load | Should -Be 'vector'
    }

    It 'cpu: with no test running (the monitor) only the sensors, missing ones null' {
        $live = ConvertTo-PCDoctorCpuProgressLive -Sample @{ cpu_temp_c = $null; cpu_clock_mhz = 3000 }
        $live.threads | Should -BeNullOrEmpty
        $live.units_per_s | Should -BeNullOrEmpty
        $live.errors | Should -BeNullOrEmpty
        $live.load | Should -BeNullOrEmpty
        $live.cpu_temp_c | Should -BeNullOrEmpty
        $live.cpu_power_w | Should -BeNullOrEmpty
        $live.cpu_clock_mhz | Should -Be 3000
    }

    It 'cpu: an unknown kernel name is not passed on' {
        $status = [pscustomobject]@{ Seconds = 0.0; Units = [long[]](0); Errors = [long[]](0); Load = 'something' }
        $live = ConvertTo-PCDoctorCpuProgressLive -Status $status
        $live.load | Should -BeNullOrEmpty
        $live.units_per_s | Should -BeNullOrEmpty
        $live.threads | Should -Be 1
    }

    It 'disk: prepare while the file is written, then the test with IOPS from its block size' {
        $prepare = ConvertTo-PCDoctorDiskProgressLive -Phase 'preparing' -CurrentTest '' -MegabytesPerSecond 1850.44 -Errors 0
        ($prepare.Keys -join ',') | Should -Be 'test,mb_s,iops,errors'
        $prepare.test | Should -Be 'prepare'
        $prepare.mb_s | Should -Be 1850.4
        $prepare.iops | Should -BeNullOrEmpty
        $random = ConvertTo-PCDoctorDiskProgressLive -Phase 'testing' -CurrentTest 'rand_read_qd1' -MegabytesPerSecond 61.44 -Errors 2
        $random.test | Should -Be 'rand_read_qd1'
        $random.iops | Should -Be 15000
        $random.errors | Should -Be 2
        $seq = ConvertTo-PCDoctorDiskProgressLive -Phase 'testing' -CurrentTest 'seq_read' -MegabytesPerSecond 1048.576 -Errors 0
        $seq.iops | Should -Be 1000
        $other = ConvertTo-PCDoctorDiskProgressLive -Phase 'cleaning up' -CurrentTest 'seq_read' -MegabytesPerSecond 10 -Errors 0
        $other.test | Should -BeNullOrEmpty
        $other.mb_s | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorDiskProgressLive -Phase 'testing' -CurrentTest 'other' -MegabytesPerSecond 10).test | Should -BeNullOrEmpty
    }

    It 'disk: time left once the file is written' {
        Get-PCDoctorDiskProgressRemaining -Percent 3 -Phase 'preparing' -Tests 6 -SecondsPerTest 10 | Should -BeNullOrEmpty
        # 7 parts of 10 s; half done = 35 s left.
        Get-PCDoctorDiskProgressRemaining -Percent 50 -Phase 'testing' -Tests 6 -SecondsPerTest 10 | Should -Be 35
        Get-PCDoctorDiskProgressRemaining -Percent 100 -Phase 'testing' -Tests 6 -SecondsPerTest 10 | Should -Be 0
    }

    It 'network: per target last, loss and median, and the Wi-Fi signal' {
        $samples = @{
            'router'  = [System.Collections.Generic.List[object]]@(2.0, $null, 4.0, 3.0)
            '1.1.1.1' = [System.Collections.Generic.List[object]]@(12.0, 14.0, 13.0, $null)
            '8.8.8.8' = [System.Collections.Generic.List[object]]@($null, $null, $null, $null)
        }
        $live = ConvertTo-PCDoctorNetworkProgressLive -Names @('router', '1.1.1.1', '8.8.8.8') -Last @(3.0, $null, $null) -Lost @(1, 1, 4) `
            -Rounds 4 -Samples $samples -WifiSignal 87
        ($live.Keys -join ',') | Should -Be 'targets,wifi_signal_pct'
        $live.wifi_signal_pct | Should -Be 87
        $targets = @($live.targets)
        $targets.Count | Should -Be 3
        $targets[0].name | Should -Be 'router'
        $targets[0].last_ms | Should -Be 3
        $targets[0].loss_pct | Should -Be 25
        $targets[0].median_ms | Should -Be 3
        $targets[1].last_ms | Should -BeNullOrEmpty
        $targets[1].median_ms | Should -Be 13
        $targets[2].loss_pct | Should -Be 100
        $targets[2].median_ms | Should -BeNullOrEmpty
        $json = ConvertTo-Json -InputObject $live -Depth 5 -Compress
        $json | Should -Match '"targets":\['
    }

    It 'network: never a name that is not one of the three targets, and null signal on a cable' {
        $live = ConvertTo-PCDoctorNetworkProgressLive -Names @('192.168.1.1', '1.1.1.1') -Last @(1.0, 2.0) -Lost @(0, 0) -Rounds 1 `
            -Samples @{ '1.1.1.1' = [System.Collections.Generic.List[object]]@(2.0) }
        @($live.targets).Count | Should -Be 1
        @($live.targets)[0].name | Should -Be '1.1.1.1'
        @($live.targets)[0].last_ms | Should -Be 2
        $live.wifi_signal_pct | Should -BeNullOrEmpty
        $empty = ConvertTo-PCDoctorNetworkProgressLive -Names @() -Last @() -Lost @() -Rounds 0 -Samples @{}
        (ConvertTo-Json -InputObject $empty -Depth 5 -Compress) | Should -Match '"targets":\[\]'
    }

    It 'memory: pass from 1, pattern, speed, GiB and errors' {
        $live = ConvertTo-PCDoctorMemoryProgressLive -Pass 1 -Passes 3 -Pattern 'own address inverse' -GigabytesPerSecond 10.26 -BytesTested 12GB -Errors 5
        ($live.Keys -join ',') | Should -Be 'pass,passes_min,pattern,gb_s,gb_tested,errors'
        $live.pass | Should -Be 2
        $live.passes_min | Should -Be 3
        $live.pattern | Should -Be 'own address inverse'
        $live.gb_s | Should -Be 10.3
        $live.gb_tested | Should -Be 12
        $live.errors | Should -Be 5
        $before = ConvertTo-PCDoctorMemoryProgressLive -Passes 0 -Pattern 'C:\x'
        $before.pass | Should -BeNullOrEmpty
        $before.pattern | Should -BeNullOrEmpty
        $before.passes_min | Should -Be 0
    }

    It 'memory: time left from how far it is, none until stopped' {
        Get-PCDoctorMemoryProgressRemaining -Percent 25 -ElapsedSeconds 60 -Passes 1 | Should -Be 180
        Get-PCDoctorMemoryProgressRemaining -Percent 25 -ElapsedSeconds 60 -Passes 0 | Should -BeNullOrEmpty
        Get-PCDoctorMemoryProgressRemaining -Percent 0 -ElapsedSeconds 1 -Passes 1 | Should -BeNullOrEmpty
    }
}

Describe 'The scripts'' -ProgressJson and -StopFile' {
    It '<_> has both as optional string parameters and writes the last progress' -ForEach @('Collect-PCDoctor.ps1', 'Test-PCDoctorDisk.ps1', 'Test-PCDoctorNetwork.ps1', 'Test-PCDoctorMemory.ps1', 'Watch-PCDoctor.ps1') {
        $path = Join-Path $PSScriptRoot "..\$_"
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $path), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        foreach ($name in @('ProgressJson', 'StopFile', 'NonInteractive')) {
            $parameter = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $name }
            $parameter | Should -Not -BeNullOrEmpty
            if ($name -ne 'NonInteractive') {
                $parameter.StaticType | Should -Be ([string])
                $parameter.DefaultValue.Extent.Text | Should -Be "''"
            }
        }
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'New-PCDoctorProgressWriter -Path \$ProgressJson -StopFile \$StopFile'
        $text | Should -Match 'Test-PCDoctorStopRequested'
        $text | Should -Match 'Complete-PCDoctorProgress'
        $text | Should -Not -Match 'Read-Host'
    }
}

Describe 'The scripts with a progress file (Windows)' {
    It 'the network test writes live pings and ends ok with its zip name' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'net'
        $json = Join-Path $TestDrive 'net-progress.json'
        $shell = (Get-Process -Id $PID).Path
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Test-PCDoctorNetwork.ps1') -Seconds 5 -NoSpecs -NonInteractive `
            -OutputDir $out -ProgressJson $json -StopFile (Join-Path $TestDrive 'net-stop') | Out-Null
        $LASTEXITCODE | Should -Be 0
        $text = [System.IO.File]::ReadAllText($json)
        Test-NoPersonalText $text
        $final = $text | ConvertFrom-Json
        $final.kind | Should -Be 'network'
        $final.done | Should -BeTrue
        $final.outcome | Should -Be 'ok'
        $final.zip | Should -Match '^PCDoctor-nettest-\d{8}-\d{6}\.zip$'
        Test-Path -LiteralPath (Join-Path $out $final.zip) | Should -BeTrue
        $names = @($final.live.targets | ForEach-Object { $_.name })
        $names | Should -Contain '1.1.1.1'
        $names | Should -Contain '8.8.8.8'
        Test-Path -LiteralPath ($json + '.tmp') | Should -BeFalse
    }

    It 'the network test stops on the stop file and still saves the result' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'net-stopped'
        $json = Join-Path $TestDrive 'net-stopped.json'
        $stop = Join-Path $TestDrive 'net-stopped-stop'
        Set-Content -LiteralPath $stop -Value 'stop'
        $shell = (Get-Process -Id $PID).Path
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Test-PCDoctorNetwork.ps1') -Seconds 600 -NoSpecs -NonInteractive `
            -OutputDir $out -ProgressJson $json -StopFile $stop | Out-Null
        $LASTEXITCODE | Should -Be 0
        $final = Read-ProgressFile $json
        $final.outcome | Should -Be 'stopped'
        $final.zip | Should -Match '^PCDoctor-nettest-'
        $folder = Join-Path $out ($final.zip -replace '\.zip$', '')
        $manifest = Get-Content -LiteralPath (Join-Path $folder 'manifest.json') -Raw | ConvertFrom-Json
        $manifest.network_test.stopped_early | Should -BeTrue
    }

    It 'the memory test stops on the stop file with outcome stopped' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'mem'
        $json = Join-Path $TestDrive 'mem.json'
        $stop = Join-Path $TestDrive 'mem-stop'
        Set-Content -LiteralPath $stop -Value 'stop'
        $shell = (Get-Process -Id $PID).Path
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Test-PCDoctorMemory.ps1') -Duration Standard -MaxMegabytes 256 `
            -NonInteractive -OutputDir $out -ProgressJson $json -StopFile $stop | Out-Null
        $final = Read-ProgressFile $json
        $final.kind | Should -Be 'memory'
        $final.done | Should -BeTrue
        $final.outcome | Should -Be 'stopped'
        $final.live.passes_min | Should -Be 3
        $final.zip | Should -Match '^PCDoctor-memtest-'
    }

    It 'the disk test writes its steps and ends with its zip name (64 MB on the temp drive)' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $letter = ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetTempPath())).Substring(0, 1)
        $free = (New-Object System.IO.DriveInfo ($letter + ':\')).AvailableFreeSpace
        if ($free -lt (3 * 64MB + 5GB)) { Set-ItResult -Skipped -Because "only $free bytes free on $($letter):"; return }
        $out = Join-Path $TestDrive 'disk'
        $json = Join-Path $TestDrive 'disk.json'
        $shell = (Get-Process -Id $PID).Path
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Test-PCDoctorDisk.ps1') -Drive $letter -SizeMB 64 -Seconds 2 `
            -NonInteractive -OutputDir $out -ProgressJson $json -StopFile (Join-Path $TestDrive 'disk-stop') | Out-Null
        $LASTEXITCODE | Should -Be 0
        $text = [System.IO.File]::ReadAllText($json)
        Test-NoPersonalText $text
        $final = $text | ConvertFrom-Json
        $final.kind | Should -Be 'disk'
        $final.outcome | Should -Be 'ok'
        $final.percent | Should -Be 100
        $final.live.errors | Should -Be 0
        $final.zip | Should -Match '^PCDoctor-disktest-\d{8}-\d{6}\.zip$'
    }

    It 'the monitor writes "monitoring" and ends after -MaxSeconds' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $json = Join-Path $TestDrive 'monitor.json'
        $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Watch-PCDoctor.ps1') -NonInteractive -NoTemperatureDriver `
            -NoDownload -MaxSeconds 3 -ProgressJson $json -StopFile (Join-Path $TestDrive 'monitor-stop') *>&1 | Out-Null
        $final = Read-ProgressFile $json
        $final.kind | Should -Be 'cpu'
        $final.done | Should -BeTrue
        $final.outcome | Should -Be 'ok'
        $final.zip | Should -BeNullOrEmpty
        @($final.live.PSObject.Properties.Name) -join ',' | Should -Be 'threads,units_per_s,errors,cpu_temp_c,cpu_power_w,cpu_clock_mhz,load'
    }

    It 'the monitor stops a CPU load test on the stop file before it begins' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'stress'
        $json = Join-Path $TestDrive 'stress.json'
        $stop = Join-Path $TestDrive 'stress-stop'
        Set-Content -LiteralPath $stop -Value 'stop'
        $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Watch-PCDoctor.ps1') -NonInteractive -NoTemperatureDriver `
            -NoDownload -LoadTest Cpu -LoadSeconds 60 -ExitAfterTest -OutputDir $out -ProgressJson $json -StopFile $stop *>&1 | Out-Null
        $final = Read-ProgressFile $json
        $final.outcome | Should -Be 'stopped'
        $final.zip | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $out -Filter 'PCDoctor-stress-*.zip' -ErrorAction SilentlyContinue).Count | Should -Be 0
    }

    It 'the check stops on the stop file after the specs and saves them' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'check'
        $json = Join-Path $TestDrive 'check.json'
        $stop = Join-Path $TestDrive 'check-stop'
        Set-Content -LiteralPath $stop -Value 'stop'
        $shell = (Get-Process -Id $PID).Path
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Collect-PCDoctor.ps1') -Mode Quick -NonInteractive -NoDownload `
            -OutputDir $out -ProgressJson $json -StopFile $stop | Out-Null
        $LASTEXITCODE | Should -Be 0
        $text = [System.IO.File]::ReadAllText($json)
        Test-NoPersonalText $text
        $final = $text | ConvertFrom-Json
        $final.kind | Should -Be 'check'
        $final.outcome | Should -Be 'stopped'
        $final.zip | Should -Match '^PCDoctor-run-\d{8}-\d{6}\.zip$'
        $folder = Join-Path $out ($final.zip -replace '\.zip$', '')
        Test-Path -LiteralPath (Join-Path $folder 'specs.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $folder 'events.json') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $folder 'disks.json') | Should -BeFalse
        $manifest = Get-Content -LiteralPath (Join-Path $folder 'manifest.json') -Raw | ConvertFrom-Json
        @($manifest.warnings) -join ' ' | Should -Match 'stopped before the end'
    }
}
