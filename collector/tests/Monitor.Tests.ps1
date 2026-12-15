# Pester 5 tests for the live monitor and the CPU load test
# (Watch-PCDoctor.ps1 and the monitor section of PCDoctorCollector.psm1).
# Run on Windows:  Invoke-Pester collector/tests

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking

    function New-Sensor([string]$Id, [string]$Type, [string]$Text, $Value, [string]$Hardware = '', [string]$Kind = '') {
        [pscustomobject]@{ SensorId = $Id; Type = $Type; Text = $Text; Value = $Value; Hardware = $Hardware; Kind = $Kind }
    }
    $script:Token = 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcd'
}

Describe 'Test-PCDoctorLiveUrl' {
    It 'takes <Url>' -ForEach @(
        @{ Url = 'http://127.0.0.1:8080/api/live/TOKEN/samples' }
        @{ Url = 'http://localhost:8080/api/live/TOKEN/samples' }
        @{ Url = 'http://[::1]:8080/api/live/TOKEN/samples' }
        @{ Url = 'http://192.168.1.20:8080/api/live/TOKEN/samples' }
        @{ Url = 'http://10.0.0.5/api/live/TOKEN/samples' }
        @{ Url = 'http://172.20.1.1:8080/api/live/TOKEN/samples' }
        @{ Url = 'https://pcdoctor.example.com/api/live/TOKEN/samples' }
    ) {
        Test-PCDoctorLiveUrl -Url $Url.Replace('TOKEN', $script:Token) | Should -BeTrue
    }

    It 'refuses <Url>' -ForEach @(
        @{ Url = 'http://pcdoctor.example.com/api/live/TOKEN/samples' }     # plain http over the internet
        @{ Url = 'http://203.0.113.9:8080/api/live/TOKEN/samples' }
        @{ Url = 'http://172.32.0.1/api/live/TOKEN/samples' }
        @{ Url = 'http://user:pw@127.0.0.1/api/live/TOKEN/samples' }        # a user name and password
        @{ Url = 'http://192.168.1.10:80@example.com/api/live/TOKEN/samples' }
        @{ Url = 'http://127.0.0.1:8080/api/live/TOKEN/samples?x=1' }
        @{ Url = 'http://127.0.0.1:8080/api/runs' }
        @{ Url = 'http://127.0.0.1:8080/api/live/short/samples' }
        @{ Url = 'http://127.0.0.1:99999/api/live/TOKEN/samples' }
        @{ Url = 'HTTP://127.0.0.1/api/live/TOKEN/samples' }
        @{ Url = "http://127.0.0.1/api/live/TOKEN/samples`n" }
        @{ Url = 'ftp://127.0.0.1/api/live/TOKEN/samples' }
        @{ Url = '' }
    ) {
        Test-PCDoctorLiveUrl -Url $Url.Replace('TOKEN', $script:Token) | Should -BeFalse
    }
}

Describe 'ConvertTo-PCDoctorLiveSensorLine' {
    It 'sends the sensors.csv columns that have a reading, then the extras, as one JSON line' {
        $sample = @{}
        foreach ($column in (Get-PCDoctorSensorColumns)) { $sample[$column] = $null }
        $sample['cpu_temp_c'] = 71.456
        $sample['gpu_load_pct'] = 98
        $sample['cpu_power_w'] = [double]::NaN
        $line = ConvertTo-PCDoctorLiveSensorLine -Seconds 12.3456 -Sample $sample -Extra ([ordered]@{ load_test = 1; 'Bad Name' = 3; load_test_errors = 0 })
        $line | Should -Not -Match "`n"
        $parsed = $line | ConvertFrom-Json
        $parsed.type | Should -Be 'sensor'
        $parsed.t | Should -Be 12.35
        $names = @($parsed.values.PSObject.Properties.Name)
        $names | Should -Be @('cpu_temp_c', 'gpu_load_pct', 'load_test', 'load_test_errors')
        $parsed.values.cpu_temp_c | Should -Be 71.46
        $parsed.values.load_test_errors | Should -Be 0
    }

    It 'gives nothing when there is no reading at all' {
        ConvertTo-PCDoctorLiveSensorLine -Seconds 1 -Sample @{ cpu_temp_c = $null } | Should -BeNullOrEmpty
    }

    It 'writes a dot for decimals whatever the region settings are' {
        $before = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
            ConvertTo-PCDoctorLiveSensorLine -Seconds 1.5 -Sample @{ cpu_temp_c = 45.25 } | Should -Match '"cpu_temp_c":45\.25'
        } finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $before }
    }
}

Describe 'The live sensor list' {
    It 'names the kind of a part from the reader or from its sensor id' {
        Get-PCDoctorHardwareKind -Kind 'GpuNvidia' -SensorId '' | Should -Be 'GpuNvidia'
        Get-PCDoctorHardwareKind -Kind '' -SensorId '/amdcpu/0/temperature/2' | Should -Be 'Cpu'
        Get-PCDoctorHardwareKind -Kind '' -SensorId '/lpc/nct6798d/0/fan/1' | Should -Be 'SuperIO'
        Get-PCDoctorHardwareKind -Kind '' -SensorId '/nvme/1/temperature/0' | Should -Be 'Storage'
        Get-PCDoctorHardwareKind -Kind 'Cooler' -SensorId '/something/0/fan/0' | Should -Be 'Other'
    }

    It 'gives each sensor type its unit' {
        Get-PCDoctorSensorUnit 'Temperature' | Should -Be 'C'
        Get-PCDoctorSensorUnit 'SmallData' | Should -Be 'MB'
        Get-PCDoctorSensorUnit 'Throughput' | Should -Be 'MB/s'
        Get-PCDoctorSensorUnit 'TimeSpan' | Should -BeNullOrEmpty
    }

    It 'groups sensors by part, with units, and leaves out what has no number' {
        $sensors = @(
            New-Sensor '/amdcpu/0/temperature/2' 'Temperature' 'Core (Tctl/Tdie)' 71.25 'AMD Ryzen 7 9800X3D' 'Cpu'
            New-Sensor '/amdcpu/0/load/0' 'Load' 'CPU Total' 98.5 'AMD Ryzen 7 9800X3D' 'Cpu'
            New-Sensor '/amdcpu/0/power/0' 'Power' 'Package' $null 'AMD Ryzen 7 9800X3D' 'Cpu'
            New-Sensor '/amdcpu/0/timespan/0' 'TimeSpan' 'Uptime' 5 'AMD Ryzen 7 9800X3D' 'Cpu'
            New-Sensor '/nic/{abc}/throughput/7' 'Throughput' 'Download Speed' 2097152 'Ethernet' 'Network'
            New-Sensor '/gpu-nvidia/0/temperature/0' 'Temperature' 'GPU Core' 61 'NVIDIA GeForce RTX 5080' 'GpuNvidia'
        )
        $tree = ConvertTo-PCDoctorSensorTree -Sensors $sensors
        $tree.Count | Should -Be 3
        $tree[0].name | Should -Be 'AMD Ryzen 7 9800X3D'
        $tree[0].kind | Should -Be 'Cpu'
        @($tree[0].sensors).Count | Should -Be 2
        $tree[0].sensors[0].unit | Should -Be 'C'
        $tree[0].sensors[0].value | Should -Be 71.25
        $tree[1].kind | Should -Be 'Network'
        $tree[1].sensors[0].value | Should -Be 2
        $tree[1].sensors[0].unit | Should -Be 'MB/s'
        $tree[2].name | Should -Be 'NVIDIA GeForce RTX 5080'
    }

    It 'names parts by kind when the source gives no names, numbering the second' {
        $sensors = @(
            New-Sensor '/nvme/0/temperature/0' 'Temperature' 'Temperature' 40
            New-Sensor '/nvme/1/temperature/0' 'Temperature' 'Temperature' 45
        )
        $tree = ConvertTo-PCDoctorSensorTree -Sensors $sensors
        $tree[0].name | Should -Be 'Drive'
        $tree[1].name | Should -Be 'Drive 2'
    }

    It 'scrubs and cuts names, and stops at the sensor limit' {
        $long = 'x' * 120
        $sensors = @(New-Sensor '/hdd/0/load/0' 'Load' 'C:\Users\John\Documents\Tax 2025.pdf' 5 $long 'Storage')
        foreach ($i in 1..30) { $sensors += New-Sensor "/hdd/0/temperature/$i" 'Temperature' "T$i" 30 $long 'Storage' }
        $tree = ConvertTo-PCDoctorSensorTree -Sensors $sensors -MaxSensors 10
        $tree[0].name.Length | Should -Be 80
        $tree[0].sensors[0].name | Should -Not -Match 'John'
        @($tree[0].sensors).Count | Should -Be 10
    }

    It 'is sent as one tree line in the agreed format' {
        $tree = ConvertTo-PCDoctorSensorTree -Sensors @(New-Sensor '/amdcpu/0/clock/1' 'Clock' 'Core #1' 4650.123 'CPU' 'Cpu')
        $line = ConvertTo-PCDoctorLiveTreeLine -Seconds 4 -Hardware $tree
        $parsed = $line | ConvertFrom-Json
        $parsed.type | Should -Be 'tree'
        $parsed.t | Should -Be 4
        @($parsed.hardware).Count | Should -Be 1
        @($parsed.hardware[0].sensors).Count | Should -Be 1
        $parsed.hardware[0].sensors[0].type | Should -Be 'Clock'
        $parsed.hardware[0].sensors[0].value | Should -Be 4650.12
        ConvertTo-PCDoctorLiveTreeLine -Seconds 4 -Hardware @() | Should -BeNullOrEmpty
    }
}

Describe 'The load test result' {
    It 'adds up units and errors and works out the score' {
        $result = ConvertTo-PCDoctorStressResult -Kind 'power' -RequestedSeconds 300 -Seconds 300.04 -Units @(1000, 2000) -Errors @(0, 3) `
            -FirstErrorSeconds 41.26 -StoppedEarly $false -PeakCpuPowerW 142.37 -PeakGpuPowerW $null
        $result.kind | Should -Be 'power'
        $result.threads | Should -Be 2
        $result.work_units | Should -Be 3000
        $result.units_per_second | Should -Be 10
        $result.units_per_second_per_thread | Should -Be @(3.33, 6.67)
        $result.errors | Should -Be 3
        $result.errors_per_thread | Should -Be @(0, 3)
        $result.first_error_seconds | Should -Be 41.3
        $result.peak_cpu_power_w | Should -Be 142.4
        $result.peak_gpu_power_w | Should -BeNullOrEmpty
        $result.stopped_early | Should -BeFalse
    }

    It 'has no first error time when there was no error' {
        $result = ConvertTo-PCDoctorStressResult -Kind 'cpu' -RequestedSeconds 60 -Seconds 60 -Units @(5) -Errors @(0) -FirstErrorSeconds -1 -StoppedEarly $true
        $result.first_error_seconds | Should -BeNullOrEmpty
        $result.stopped_early | Should -BeTrue
    }

    It 'is sent to the Monitor page as one benchmark line' {
        $result = ConvertTo-PCDoctorStressResult -Kind 'cpu' -RequestedSeconds 300 -Seconds 300 -Units @(3000) -Errors @(2) -FirstErrorSeconds 5 -StoppedEarly $false
        $parsed = (ConvertTo-PCDoctorLiveBenchmarkLine -Result $result -StartSeconds 12 -EndSeconds 312.4) | ConvertFrom-Json
        $parsed.type | Should -Be 'benchmark'
        $parsed.name | Should -Be 'cpu'
        $parsed.version | Should -Be 1
        $parsed.score | Should -Be 10
        $parsed.errors | Should -Be 2
        $parsed.t_end | Should -Be 312.4
        $parsed.completed | Should -BeTrue
    }

    It 'takes the peak of one column, skipping empty readings' {
        $samples = @(@{ cpu_power_w = 80 }, @{ cpu_power_w = $null }, @{ cpu_power_w = 121.5 }, @{ gpu_power_w = 300 })
        Get-PCDoctorSamplePeak -Samples $samples -Column 'cpu_power_w' | Should -Be 121.5
        Get-PCDoctorSamplePeak -Samples $samples -Column 'ram_used_pct' | Should -BeNullOrEmpty
    }

    It 'shows the main readings on one line' {
        $line = Format-PCDoctorMonitorLine -Sample @{ cpu_temp_c = 71.5; cpu_load_pct = 98; gpu_temp_c = $null; ram_used_pct = 41 }
        $line | Should -Match '^CPU 71[.,]5 C 98% \| GPU - \| RAM 41%$'
    }
}

Describe 'The CPU load test itself' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
    It 'loads the threads, counts work units and finds no errors on a healthy PC' {
        $threads = Start-PCDoctorLoadTest -Threads 2
        $threads | Should -Be 2
        Start-Sleep -Milliseconds 1500
        $running = Get-PCDoctorLoadTestStatus
        $running.Running | Should -BeTrue
        $status = Stop-PCDoctorLoadTest
        $status.Running | Should -BeFalse
        @($status.Units).Count | Should -Be 2
        foreach ($count in $status.Units) { $count | Should -BeGreaterThan 0 }
        ($status.Errors | Measure-Object -Sum).Sum | Should -Be 0
        $status.FirstErrorSeconds | Should -Be -1
        $status.Seconds | Should -BeGreaterThan 1
    }
}

Describe 'Open-PCDoctorSensorSource' {
    BeforeEach {
        Mock -ModuleName PCDoctorCollector Find-PCDoctorNvidiaSmi { $null }
        Mock -ModuleName PCDoctorCollector Install-PCDoctorPawnIO { 'oem42.inf' }
        Mock -ModuleName PCDoctorCollector Start-PCDoctorDriverGuard { [pscustomobject]@{ Id = 1 } }
        Mock -ModuleName PCDoctorCollector Copy-PCDoctorTemperatureTools { [ordered]@{ Installer = 'C:\secure\PawnIO_setup.exe'; LibraryDir = 'C:\secure\lib'; Folder = 'C:\secure' } }
        Mock -ModuleName PCDoctorCollector Start-PCDoctorLhmReader { [pscustomobject]@{ Process = [pscustomobject]@{ HasExited = $false }; OutFile = 'x' } }
        Mock -ModuleName PCDoctorCollector Get-PCDoctorLhmReaderSensors { @([pscustomobject]@{ SensorId = '/amdcpu/0/temperature/0'; Type = 'Temperature'; Text = 'Core (Tctl/Tdie)'; Value = 50 }) }
        Mock -ModuleName PCDoctorCollector Test-PCDoctorPawnIOInstalled { $false }
        Mock -ModuleName PCDoctorCollector Get-PCDoctorTemperatureTools { [ordered]@{ Version = '2.2.0.0'; Problem = $null } }
        Mock -ModuleName PCDoctorCollector Get-PCDoctorLhmSensors { $null }
    }

    It 'uses LibreHardwareMonitor when it runs, and installs nothing' {
        Mock -ModuleName PCDoctorCollector Get-PCDoctorLhmSensors { @([pscustomobject]@{ SensorId = '/amdcpu/0/load/0'; Type = 'Load'; Text = 'CPU Total'; Value = 5 }) }
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -Elevated
        $state.Source | Should -Be 'librehardwaremonitor'
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'asks before installing the driver, and a no installs nothing' {
        $script:asked = @()
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -Elevated -Ask { param($What) $script:asked += $What; $false }
        $script:asked | Should -Be @('install')
        $state.Source | Should -Be 'windows'
        $state.Reason | Should -Match 'not allowed'
        $state.Driver.asked | Should -BeTrue
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'installs nothing without a question or -InstallDriver' {
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -Elevated
        $state.Source | Should -Be 'windows'
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'with -InstallDriver starts the guard first, then installs and reads through the driver' {
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -Elevated
        $state.Source | Should -Be 'librehardwaremonitorlib'
        $state.Driver.installed_by_collector | Should -BeTrue
        $state.Driver.package | Should -Be 'oem42.inf'
        Should -Invoke -ModuleName PCDoctorCollector Start-PCDoctorDriverGuard -Times 1 -Exactly
    }

    It 'never installs without administrator rights' {
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver
        $state.Source | Should -Be 'windows'
        $state.Reason | Should -Match 'administrator'
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'leaves the driver alone with -NoDriver' {
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -NoDriver -Elevated
        $state.Source | Should -Be 'windows'
        $state.Driver | Should -BeNullOrEmpty
        Should -Invoke -ModuleName PCDoctorCollector Get-PCDoctorTemperatureTools -Times 0 -Exactly
    }
}

Describe 'Close-PCDoctorSensorSource' {
    BeforeEach {
        Mock -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO { [ordered]@{ clean = $true } }
        Mock -ModuleName PCDoctorCollector Stop-PCDoctorLhmReader { }
    }

    It 'removes a driver the monitor installed, once' {
        $driver = [ordered]@{ installed_by_collector = $true; install_started = $true; already_installed = $false; removed = $null; package = 'oem42.inf'; installer_path = 'x'; secure_folder = $null }
        $state = [ordered]@{ Reader = [pscustomobject]@{}; Driver = $driver; Log = (New-Object System.Collections.Generic.List[string]) }
        Close-PCDoctorSensorSource -State $state | Should -BeTrue
        Close-PCDoctorSensorSource -State $state | Should -BeTrue
        $driver.removed | Should -BeTrue
        Should -Invoke -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO -Times 1 -Exactly
        Should -Invoke -ModuleName PCDoctorCollector Stop-PCDoctorLhmReader -Times 1 -Exactly
    }

    It 'leaves a PawnIO that was already on the PC' {
        $driver = [ordered]@{ installed_by_collector = $false; install_started = $false; already_installed = $true; removed = $null; package = $null; installer_path = $null; secure_folder = $null }
        $state = [ordered]@{ Reader = $null; Driver = $driver; Log = (New-Object System.Collections.Generic.List[string]) }
        Close-PCDoctorSensorSource -State $state | Should -BeTrue
        Should -Invoke -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'says so when the driver could not be removed completely' {
        Mock -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO { [ordered]@{ clean = $false } }
        $driver = [ordered]@{ installed_by_collector = $true; install_started = $true; already_installed = $false; removed = $null; package = 'oem42.inf'; installer_path = 'x'; secure_folder = $null }
        $state = [ordered]@{ Reader = $null; Driver = $driver; Log = (New-Object System.Collections.Generic.List[string]) }
        Close-PCDoctorSensorSource -State $state | Should -BeFalse
        ($state.Log -join ' ') | Should -Match 'could not be removed'
    }
}

Describe 'Watch-PCDoctor.ps1' {
    BeforeAll {
        $script:Watch = Join-Path $PSScriptRoot '..\Watch-PCDoctor.ps1'
    }

    It 'parses, and asks every question through Read-PCDoctorAnswer' {
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $script:Watch), [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
        $text = Get-Content -LiteralPath $script:Watch -Raw
        $text | Should -Not -Match 'Read-Host'
        # A browser is never started from the monitor (it may run as administrator).
        $text | Should -Not -Match 'Start-Process\s+\$link|Start-Process\s+"http'
    }

    It 'refuses a live address it must not send to, before reading anything' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $output = & $powershell -NoProfile -ExecutionPolicy Bypass -File $script:Watch -NonInteractive -LiveUrl "http://203.0.113.9/api/live/$($script:Token)/samples" 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'not one PC Doctor sends to'
    }

    It 'runs a 30-second CPU load test and saves it as a run' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'runs'
        $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $script:Watch -NonInteractive -NoTemperatureDriver -NoDownload `
            -LoadTest Cpu -LoadSeconds 30 -ExitAfterTest -OutputDir $out *>&1 | Out-Null
        $LASTEXITCODE | Should -Be 0
        $zip = @(Get-ChildItem -LiteralPath $out -Filter 'PCDoctor-stress-*.zip')
        $zip.Count | Should -Be 1
        $folder = Join-Path $out ($zip[0].BaseName)
        $manifest = Get-Content -LiteralPath (Join-Path $folder 'manifest.json') -Raw | ConvertFrom-Json
        $manifest.mode | Should -Be 'stress'
        $manifest.stress_test.kind | Should -Be 'cpu'
        $manifest.stress_test.errors | Should -Be 0
        $manifest.stress_test.threads | Should -Be ([Environment]::ProcessorCount)
        $manifest.stress_test.units_per_second | Should -BeGreaterThan 0
        $manifest.stress_test.seconds | Should -BeGreaterOrEqual 29
        $rows = @(Get-Content -LiteralPath (Join-Path $folder 'sensors.csv'))
        $rows[0] | Should -Be (Get-PCDoctorSensorHeader)
        $rows.Count | Should -BeGreaterThan 20
        Test-Path -LiteralPath (Join-Path $folder 'presentmon.csv') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $folder 'specs.json') | Should -BeTrue
    }
}
