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

    It 'gives two parts with the same name their own names, still at most 80 characters' {
        # Two identical drives: the dashboard keeps each sensor's figures under
        # the part's name, so they must not share one.
        $long = 'y' * 80
        $sensors = @(
            New-Sensor '/nvme/0/temperature/0' 'Temperature' 'Temperature' 40 'Samsung SSD 990 PRO 2TB' 'Storage'
            New-Sensor '/nvme/1/temperature/0' 'Temperature' 'Temperature' 45 'Samsung SSD 990 PRO 2TB' 'Storage'
            New-Sensor '/nvme/2/temperature/0' 'Temperature' 'Temperature' 46 'Samsung SSD 990 PRO 2TB' 'Storage'
            New-Sensor '/hdd/3/temperature/0' 'Temperature' 'Temperature' 30 $long 'Storage'
            New-Sensor '/hdd/4/temperature/0' 'Temperature' 'Temperature' 31 $long 'Storage'
            New-Sensor '/hdd/5/temperature/0' 'Temperature' 'Temperature' 32
        )
        $tree = ConvertTo-PCDoctorSensorTree -Sensors $sensors
        $names = @($tree | ForEach-Object { $_.name })
        $names[0..2] | Should -Be @('Samsung SSD 990 PRO 2TB', 'Samsung SSD 990 PRO 2TB 2', 'Samsung SSD 990 PRO 2TB 3')
        $names[4].Length | Should -Be 80
        $names[4] | Should -Match ' 2$'
        $names[5] | Should -Be 'Drive'
        @($names | Sort-Object -Unique).Count | Should -Be 6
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

    It 'records the load test version and the kernel that ran' {
        $result = ConvertTo-PCDoctorStressResult -Kind 'cpu' -RequestedSeconds 60 -Seconds 60 -Units @(5) -Errors @(0) -FirstErrorSeconds -1 -StoppedEarly $false -Load 'vector4' -Lanes 4
        $result.load_version | Should -Be 2
        $result.load | Should -Be 'vector4'
        $result.load_lanes | Should -Be 4
        # An older status without the kernel: the version is still there.
        $older = ConvertTo-PCDoctorStressResult -Kind 'cpu' -RequestedSeconds 60 -Seconds 60 -Units @(5) -Errors @(0) -FirstErrorSeconds -1 -StoppedEarly $false
        $older.load_version | Should -Be 2
        $older.load | Should -BeNullOrEmpty
        $older.load_lanes | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorStressResult -Kind 'cpu' -Seconds 1 -Units @(1) -Errors @(0) -Load 'turbo' -Lanes 4).load | Should -BeNullOrEmpty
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
        # Load test version 2 (2026-12-19): the page shows it next to the score.
        $parsed.version | Should -Be 2
        $parsed.score | Should -Be 10
        $parsed.errors | Should -Be 2
        $parsed.t_end | Should -Be 312.4
        $parsed.completed | Should -BeTrue
    }

    It 'sends the running test''s figures, in 64-bit sums, and caps the error count the live page can take' {
        # Over 2^31 work units, and more errors than the live page's limit of
        # a million (a CPU that fails every unit gets there within a minute).
        $status = [pscustomobject]@{ Seconds = 100.0; Units = [long[]]@(3000000000, 3000000000); Errors = [long[]]@(1500000, 1500000) }
        $extra = ConvertTo-PCDoctorLoadTestExtra -Status $status -Kind 'power' -LoadSeconds 300
        $extra.load_test | Should -Be 2
        $extra.load_test_units_per_s | Should -Be 60000000
        $extra.load_test_errors | Should -Be 999999
        $extra.load_test_seconds_left | Should -Be 200
        Get-PCDoctorLoadTestErrorCount -Status $status | Should -Be 3000000
        $parsed = (ConvertTo-PCDoctorLiveSensorLine -Seconds 1 -Sample @{ cpu_temp_c = 80 } -Extra $extra) | ConvertFrom-Json
        $parsed.values.load_test_errors | Should -Be 999999
        $none = ConvertTo-PCDoctorLoadTestExtra -Status $null
        $none.load_test | Should -Be 0
        @($none.Keys).Count | Should -Be 1
        (ConvertTo-PCDoctorLoadTestExtra -Status ([pscustomobject]@{ Seconds = 400.0; Units = [long[]]@(1); Errors = [long[]]@(0) }) -LoadSeconds 300).load_test_seconds_left | Should -Be 0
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

Describe 'Send-PCDoctorLiveBatch' {
    BeforeAll {
        Add-Type -AssemblyName System.Net.Http
        function New-FakeLive {
            # A live client whose PostAsync keeps the bodies and answers 200.
            $posted = New-Object System.Collections.Generic.List[string]
            $client = [pscustomobject]@{ Posted = $posted }
            $client | Add-Member -MemberType ScriptMethod -Name PostAsync -Value {
                param($Url, $Content)
                $null = $Url  # PostAsync(url, content): only the body is kept
                $this.Posted.Add($Content.ReadAsStringAsync().Result)
                $source = New-Object 'System.Threading.Tasks.TaskCompletionSource[System.Net.Http.HttpResponseMessage]'
                $source.SetResult((New-Object System.Net.Http.HttpResponseMessage([System.Net.HttpStatusCode]::OK)))
                return $source.Task
            }
            [pscustomobject]@{
                Url = 'http://127.0.0.1/x'; Client = $client; Queue = (New-Object System.Collections.Generic.List[string])
                Task = $null; InFlight = 0; Sent = 0; Problem = $null; Gone = $false
            }
        }
    }

    It 'keeps each request under the server''s byte limit when names are not plain ASCII' {
        # 150,000 characters of 2 bytes each: two of these lines are 600 KB,
        # over the server's 512 KB, although only 300,000 characters.
        $line = '{"type":"tree","n":"' + ([string][char]0xE9 * 150000) + '"}'
        $live = New-FakeLive
        Send-PCDoctorLiveBatch -Live $live -Lines @($line, $line, $line)
        $live.Client.Posted.Count | Should -Be 1
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $utf8.GetByteCount($live.Client.Posted[0]) | Should -BeLessOrEqual 400000
        $live.Queue.Count | Should -Be 2
        Send-PCDoctorLiveBatch -Live $live
        $live.Client.Posted.Count | Should -Be 2
        $live.Sent | Should -Be 1
        $live.Queue.Count | Should -Be 1
    }

    It 'leaves out a line too big to ever send' {
        $live = New-FakeLive
        Send-PCDoctorLiveBatch -Live $live -Lines @(('x' * 400001), '{"type":"end"}')
        $live.Client.Posted.Count | Should -Be 1
        $live.Client.Posted[0] | Should -Be ('{"type":"end"}' + "`n")
    }
}

Describe 'The temperature driver lock' {
    It 'is busy while another holder has it, and taken over when that holder ends without letting go' {
        $name = 'Local\PCDoctorTest-' + [guid]::NewGuid().ToString('N')
        $ready = New-Object System.Threading.ManualResetEvent($false)
        $release = New-Object System.Threading.ManualResetEvent($false)
        # Another thread holds it, as another monitor would.
        $other = [powershell]::Create()
        $null = $other.AddScript({
                param($Name, $Ready, $Release)
                $mutex = New-Object System.Threading.Mutex($false, $Name)
                $null = $mutex.WaitOne(0)
                $null = $Ready.Set()
                $null = $Release.WaitOne(20000)
            }).AddArgument($name).AddArgument($ready).AddArgument($release)
        $async = $other.BeginInvoke()
        try {
            $ready.WaitOne(20000) | Should -BeTrue
            $busy = Enter-PCDoctorDriverLock -Name $name
            $busy.Busy | Should -BeTrue
            $busy.Mutex | Should -BeNullOrEmpty
        } finally {
            $null = $release.Set()
            $null = $other.EndInvoke($async)
            $other.Dispose()
        }
        # Its thread is gone without releasing it: abandoned, so ours.
        $lock = Enter-PCDoctorDriverLock -Name $name -WaitMilliseconds 10000
        $lock.Busy | Should -BeFalse
        $lock.Mutex | Should -Not -BeNullOrEmpty
        Exit-PCDoctorDriverLock -Lock $lock
        Exit-PCDoctorDriverLock -Lock $lock
        $lock.Mutex | Should -BeNullOrEmpty
    }

    It 'is taken by the guard before it touches the driver' {
        InModuleScope PCDoctorCollector {
            $errors = $null
            [System.Management.Automation.Language.Parser]::ParseInput($script:DriverGuardScript, [ref]$null, [ref]$errors) | Out-Null
            $errors | Should -BeNullOrEmpty
            $script:DriverGuardScript | Should -Match 'Enter-PCDoctorDriverLock -Name \$LockName'
            $script:DriverGuardScript.IndexOf('Enter-PCDoctorDriverLock') | Should -BeLessThan $script:DriverGuardScript.IndexOf('Uninstall-PCDoctorPawnIO')
        }
    }
}

Describe 'The load test kernels' {
    # Load test version 2 (2026-12-19): version 1 ran one chain of square
    # roots and divisions, each waiting for the last, and a Ryzen 7 9800X3D
    # drew 84 W at 54 C under it. These check what CI can: every kernel
    # compiles to optimized code and gets exactly the scalar answer. Only a
    # real PC shows the power and temperature.
    BeforeAll {
        if ($PSVersionTable.PSEdition -ne 'Core') {
            # Windows PowerShell 5.1 takes Vector<T> from the collector's own
            # System.Numerics.Vectors (tools\lhm, from 1.0.10). The unit tests
            # run before anything fetches the tools, so fetch that one package
            # here by its pin, as collector_build.py does.
            $pins = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\temperature-tools.json') -Raw | ConvertFrom-Json
            $pin = @($pins.libraries) | Where-Object { [string]$_.id -eq 'system.numerics.vectors' } | Select-Object -First 1
            $lhm = Join-Path $TestDrive 'tools\lhm'
            $null = New-Item -ItemType Directory -Path $lhm -Force
            $package = Join-Path $TestDrive 'vectors.nupkg'
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $url = 'https://api.nuget.org/v3-flatcontainer/{0}/{1}/{0}.{1}.nupkg' -f $pin.id, $pin.version
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Invoke-WebRequest -Uri $url -OutFile $package -UseBasicParsing -TimeoutSec 60
                    break
                } catch {
                    if ($attempt -ge 3) { throw }
                    Start-Sleep -Seconds (5 * $attempt)
                }
            }
            (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash | Should -Be ([string]$pin.sha256).ToUpperInvariant()
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive = [System.IO.Compression.ZipFile]::OpenRead($package)
            try {
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($archive.GetEntry([string]$pin.dll), (Join-Path $lhm 'System.Numerics.Vectors.dll'), $true)
            } finally { $archive.Dispose() }
            & (Get-Module PCDoctorCollector) { param($Dir) $script:LoadToolsDir = $Dir; $script:LoadKernel = $null } (Join-Path $TestDrive 'tools')
        }
        $script:Kernel = InModuleScope PCDoctorCollector { Select-PCDoctorLoadKernel }
        $script:Built = InModuleScope PCDoctorCollector {
            $built = @{}
            foreach ($name in @('vector', 'vector4', 'scalar')) { $built[$name] = Add-PCDoctorLoadKernel -Name $name }
            $built
        }
    }

    It 'builds the scalar kernel and a vector kernel' {
        $script:Built.scalar | Should -BeTrue
        # PowerShell 7 has Vector<T>; Windows PowerShell 5.1 has at least
        # Vector4 (.NET Framework 4.6 and later).
        $script:Built.vector4 | Should -BeTrue
        # Vector<T>: built into PowerShell 7, and on Windows PowerShell 5.1
        # from the bundled System.Numerics.Vectors.
        $script:Built.vector | Should -BeTrue
    }

    It 'runs the Vector<T> kernel, not Vector4 or scalar code, on a CPU with AVX2' {
        # GitHub's runners have AVX2: 8 floats per instruction, on Windows
        # PowerShell 5.1 as on PowerShell 7.
        $script:Kernel.Name | Should -Be 'PCDoctorLoadKernelVector'
        [PCDoctorLoadKernelVector]::Lanes | Should -BeGreaterOrEqual 8
    }

    It 'takes Vector<T> on Windows PowerShell 5.1 from the bundled, checked file' -Skip:($PSVersionTable.PSEdition -eq 'Core') {
        $vectors = @([PCDoctorLoadKernelVector].Assembly.GetReferencedAssemblies() | Where-Object { $_.Name -eq 'System.Numerics.Vectors' })
        $vectors.Count | Should -Be 1
        $vectors[0].Version | Should -Be ([version]'4.1.6.0')
        [System.Numerics.Vector[float]].Assembly.GetName().Version | Should -Be ([version]'4.1.6.0')
    }

    It 'has every kernel get exactly the scalar answer' {
        foreach ($name in @('vector', 'vector4')) {
            if (-not $script:Built[$name]) { continue }
            $type = ('PCDoctorLoadKernel' + $(if ($name -eq 'vector') { 'Vector' } else { 'Vector4' })) -as [type]
            [PCDoctorLoadTest]::Agree($type, [PCDoctorLoadKernelScalar]) | Should -BeTrue -Because "the $name kernel must compute the same numbers"
        }
    }

    It 'gets the same answer every time, and a different one from other numbers' {
        $first = New-Object int[] 2048
        $firstIntegers = New-Object uint32[] 2048
        $again = New-Object int[] 2048
        $againIntegers = New-Object uint32[] 2048
        [PCDoctorLoadTest]::RunOnce($script:Kernel, $first, $firstIntegers)
        [PCDoctorLoadTest]::RunOnce($script:Kernel, $again, $againIntegers)
        ($again -join ',') | Should -Be ($first -join ',')
        ($againIntegers -join ',') | Should -Be ($firstIntegers -join ',')
        # Not all zero or all one value: the numbers really were worked on.
        [System.Collections.Generic.HashSet[int]]::new([int[]]$first).Count | Should -BeGreaterThan 1000
        [System.Collections.Generic.HashSet[uint32]]::new([uint32[]]$firstIntegers).Count | Should -BeGreaterThan 1000
    }

    It 'compiles the load test with the JIT optimizer on' {
        # PowerShell 7 builds Add-Type code in debug mode unless told
        # otherwise: the JIT does not optimize it and the load is far lighter.
        foreach ($type in @([PCDoctorLoadTest], $script:Kernel)) {
            $debuggable = @($type.Assembly.GetCustomAttributes([System.Diagnostics.DebuggableAttribute], $false))
            if ($debuggable.Count -gt 0) { $debuggable[0].IsJITOptimizerDisabled | Should -BeFalse -Because "$($type.Name) must be optimized" }
        }
    }

    It 'counts a wrong answer as an error' {
        # A kernel that gets a different answer on every other unit after
        # the reference: the test must count those, not just run.
        Add-Type -TypeDefinition @'
using System;
using System.Threading;
public static class PCDoctorFaultyLoadKernel {
    static int calls;
    public static string Name { get { return "faulty"; } }
    public static int Lanes { get { return 1; } }
    public static object NewState() { return new object(); }
    public static void Unit(object state, int[] floats, uint[] integers) {
        int call = Interlocked.Increment(ref calls);
        for (int i = 0; i < floats.Length; i++) { floats[i] = i; integers[i] = (uint)i; }
        if (call > 2 && call % 2 == 0) { integers[7] = 99; }
    }
}
'@
        [PCDoctorLoadTest]::Start(1, [PCDoctorFaultyLoadKernel]) | Should -Be 1
        Start-Sleep -Milliseconds 300
        $status = Stop-PCDoctorLoadTest
        $status.Load | Should -Be 'faulty'
        $units = [long]$status.Units[0]
        $errors = [long]$status.Errors[0]
        $errors | Should -BeGreaterThan 0
        $errors | Should -BeLessThan $units
        $status.FirstErrorSeconds | Should -BeGreaterOrEqual 0
    }
}

Describe 'Get-PCDoctorVectorsLibrary' {
    It 'takes only the pinned System.Numerics.Vectors.dll' {
        $tools = Join-Path $TestDrive 'tools'
        $lhm = Join-Path $tools 'lhm'
        $null = New-Item -ItemType Directory -Path $lhm -Force
        & (Get-Module PCDoctorCollector) { param($Dir) Get-PCDoctorVectorsLibrary -ToolsDir $Dir } $tools | Should -BeNullOrEmpty
        [System.IO.File]::WriteAllBytes((Join-Path $lhm 'System.Numerics.Vectors.dll'), [byte[]](1..64))
        & (Get-Module PCDoctorCollector) { param($Dir) Get-PCDoctorVectorsLibrary -ToolsDir $Dir } $tools | Should -BeNullOrEmpty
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
        $status.Load | Should -BeIn @('vector', 'vector4', 'scalar')
        $status.Lanes | Should -BeGreaterOrEqual 1
        $status.LoadVersion | Should -Be 2
    }

    It 'uses every logical processor, in every processor group' {
        # Windows PowerShell 5.1 counts one processor group only (64 on a
        # 128-thread PC), and a process's threads stay in one group: half
        # the CPU went unloaded (bug hunt 6).
        $threads = Start-PCDoctorLoadTest
        $null = Stop-PCDoctorLoadTest
        $threads | Should -Be ([PCDoctorLoadTest]::LogicalProcessorCount())
        [PCDoctorLoadTest]::LogicalProcessorCount() | Should -BeGreaterOrEqual ([Environment]::ProcessorCount)
        $sizes = [int[]]@(64, 64)
        $groups = @(0..127 | ForEach-Object { [PCDoctorLoadTest]::GroupFor($_, $sizes) })
        @($groups | Where-Object { $_ -eq 0 }).Count | Should -Be 64
        @($groups | Where-Object { $_ -eq 1 }).Count | Should -Be 64
        [PCDoctorLoadTest]::GroupFor(47, [int[]]@(48, 48, 32)) | Should -Be 0
        [PCDoctorLoadTest]::GroupFor(48, [int[]]@(48, 48, 32)) | Should -Be 1
        [PCDoctorLoadTest]::GroupFor(127, [int[]]@(48, 48, 32)) | Should -Be 2
        [PCDoctorLoadTest]::GroupFor(5, $null) | Should -Be 0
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

    It 'leaves the driver to another PC Doctor window that holds the lock' {
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -Elevated -DriverBusy
        $state.Source | Should -Be 'windows'
        $state.Reason | Should -Match 'another PC Doctor window'
        $state.Driver | Should -BeNullOrEmpty
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 0 -Exactly
    }

    It 'removes the driver it installed when it stops halfway (an error, or Ctrl+C)' {
        Mock -ModuleName PCDoctorCollector Start-PCDoctorLhmReader { throw 'stopped' }
        Mock -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO { [ordered]@{ clean = $true } }
        Mock -ModuleName PCDoctorCollector Stop-PCDoctorLhmReader { }
        Mock -ModuleName PCDoctorCollector Remove-Item { }
        { Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -Elevated } | Should -Throw
        Should -Invoke -ModuleName PCDoctorCollector Install-PCDoctorPawnIO -Times 1 -Exactly
        Should -Invoke -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO -Times 1 -Exactly
    }

    It 'removes nothing when it finishes normally' {
        Mock -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO { [ordered]@{ clean = $true } }
        $state = Open-PCDoctorSensorSource -CollectorDir $TestDrive -InstallDriver -Elevated
        $state.Source | Should -Be 'librehardwaremonitorlib'
        Should -Invoke -ModuleName PCDoctorCollector Uninstall-PCDoctorPawnIO -Times 0 -Exactly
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
        $manifest.stress_test.load_version | Should -Be 2
        $manifest.stress_test.load | Should -BeIn @('vector', 'vector4')
        $manifest.stress_test.load_lanes | Should -BeGreaterOrEqual 4
        $rows = @(Get-Content -LiteralPath (Join-Path $folder 'sensors.csv'))
        $rows[0] | Should -Be (Get-PCDoctorSensorHeader)
        $rows.Count | Should -BeGreaterThan 20
        Test-Path -LiteralPath (Join-Path $folder 'presentmon.csv') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $folder 'specs.json') | Should -BeTrue
    }
}
