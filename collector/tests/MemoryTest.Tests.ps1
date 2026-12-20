# Pester 5 tests for the memory test (PCDoctorMemoryTest.psm1 and
# Test-PCDoctorMemory.ps1). Run on Windows:
#   Invoke-Pester collector/tests
# The pure functions run anywhere; the compiled test runs on small areas of
# memory (128-256 MB), with a bit flipped on purpose to prove it is found.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorMemoryTest.psm1') -Force -DisableNameChecking

    # Values above Int64's range are made from strings: PowerShell arithmetic
    # on them can turn into a double and lose the low bits.
    $script:AllOnes = [uint64]'18446744073709551615'          # 0xFFFFFFFFFFFFFFFF
    $script:AllOnesBut4 = [uint64]'18446744073709551599'      # 0xFFFFFFFFFFFFFFEF
    $script:TopBit = [uint64]'9223372036854775808'            # 0x8000000000000000

    function New-FakeFault([int]$Pass, [string]$Pattern, [uint64]$Expected, [uint64]$Actual, [int64]$Offset, [uint64]$Differing, [int[]]$Bits) {
        # As the C# Fault class gives them (Differing and BitNumbers are computed there).
        [pscustomobject]@{ Pass = $Pass; Pattern = $Pattern; Expected = $Expected; Actual = $Actual; Offset = $Offset; Differing = $Differing; BitNumbers = $Bits }
    }

    function Invoke-SmallTest([int]$FaultPattern = -1, [int64]$FaultOffset = 0, [uint64]$FaultMask = 0, [int]$Passes = 1, [double]$MinSeconds = 0) {
        Initialize-PCDoctorMemoryTester
        $tester = New-Object PCDoctorMemory.Tester ([int64]64MB)
        $tester.TargetBytes = 128MB
        $tester.ReserveBytes = 0
        $tester.BackoffBelowBytes = 0
        $tester.ReleaseUntilBytes = 0
        $tester.Passes = $Passes
        $tester.MinSeconds = $MinSeconds
        $tester.Threads = 2
        $tester.FaultPattern = $FaultPattern
        $tester.FaultPass = 0
        $tester.FaultOffset = $FaultOffset
        $tester.FaultMask = $FaultMask
        $tester.Start()
        if (-not $tester.Wait(300000)) { $tester.RequestStop('stopped'); [void]$tester.Wait(30000) }
        return $tester
    }
}

Describe 'Get-PCDoctorMemoryTestPlan' {
    It 'keeps 15% of 32 GB free and tests the rest of the free memory in whole chunks' {
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 32GB -AvailableBytes 26GB
        $plan.reserve_bytes | Should -Be ([int64][math]::Ceiling(32GB * 0.15))
        $plan.test_bytes % 64MB | Should -Be 0
        $plan.test_bytes | Should -BeLessOrEqual (26GB - $plan.reserve_bytes)
        $plan.test_bytes | Should -BeGreaterThan (26GB - $plan.reserve_bytes - 64MB)
        $plan.chunks | Should -Be ($plan.test_bytes / 64MB)
        $plan.enough | Should -BeTrue
    }

    It 'keeps at least 1 GB free on a small PC' {
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 4GB -AvailableBytes 2GB
        $plan.reserve_bytes | Should -Be 1GB
        $plan.test_bytes | Should -Be 1GB
    }

    It 'gives back below half the reserve and stops at three quarters' {
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 16GB -AvailableBytes 12GB
        $plan.reserve_bytes | Should -Be ([int64][math]::Ceiling(16GB * 0.15))
        $plan.backoff_below_bytes | Should -Be ([int64][math]::Floor($plan.reserve_bytes / 2))
        $plan.release_until_bytes | Should -Be ([int64][math]::Floor($plan.reserve_bytes * 3 / 4))
    }

    It 'tests nothing when too little is free' {
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 4GB -AvailableBytes 1200MB
        $plan.test_bytes | Should -Be 128MB
        $plan.enough | Should -BeFalse
        (Get-PCDoctorMemoryTestPlan -TotalBytes 8GB -AvailableBytes 500MB).test_bytes | Should -Be 0
        (Get-PCDoctorMemoryTestPlan -TotalBytes 0 -AvailableBytes -5).test_bytes | Should -Be 0
    }

    It 'honours a size limit and the 32-bit limit' {
        (Get-PCDoctorMemoryTestPlan -TotalBytes 32GB -AvailableBytes 26GB -MaxBytes 300MB).test_bytes | Should -Be 256MB
        (Get-PCDoctorMemoryTestPlan -TotalBytes 32GB -AvailableBytes 26GB -Is64BitProcess $false).test_bytes | Should -Be 1GB
    }
}

Describe 'Get-PCDoctorMemoryTestPasses' {
    It 'is one pass, three, or until stopped' {
        Get-PCDoctorMemoryTestPasses -Duration Quick | Should -Be 1
        Get-PCDoctorMemoryTestPasses -Duration Standard | Should -Be 3
        Get-PCDoctorMemoryTestPasses -Duration UntilStopped | Should -Be 0
        { Get-PCDoctorMemoryTestPasses -Duration Forever } | Should -Throw
    }
}

Describe 'Get-PCDoctorMemoryTestMinSeconds' {
    It 'is at least 3 minutes, 15 minutes, or nothing (until stopped)' {
        # One pass over 14.1 GB took 9.5 s on a DDR5 desktop: a one-pass
        # Quick test was too short to be good evidence.
        Get-PCDoctorMemoryTestMinSeconds -Duration Quick | Should -Be 180
        Get-PCDoctorMemoryTestMinSeconds -Duration Standard | Should -Be 900
        Get-PCDoctorMemoryTestMinSeconds -Duration UntilStopped | Should -Be 0
        { Get-PCDoctorMemoryTestMinSeconds -Duration Forever } | Should -Throw
    }
}

Describe 'Format-PCDoctorMemoryTestProgress' {
    It 'shows percent, pass, pattern, speed and errors' {
        $line = Format-PCDoctorMemoryTestProgress -Percent 42.7 -Pass 1 -Passes 3 -Pattern 'moving inversions' -GigabytesPerSecond 9.84 -Errors 0
        $line | Should -Be ' 42%  pass 2 of 3  moving inversions  9.8 GB/s  errors: 0'
    }

    It 'says when it runs until stopped' {
        $line = Format-PCDoctorMemoryTestProgress -Percent 150 -Pass 4 -Passes 0 -Pattern 'random' -GigabytesPerSecond 0 -Errors 7
        $line | Should -Match '^100%  pass 5 \(until stopped'
        $line | Should -Match 'errors: 7$'
    }

    It 'shows the time run and the least time when the test is time based' {
        $line = Format-PCDoctorMemoryTestProgress -Percent 40 -Pass 7 -Passes 1 -Pattern 'random' -GigabytesPerSecond 32.5 -Errors 0 -MinSeconds 180 -ElapsedSeconds 72.9
        $line | Should -Be ' 40%  pass 8, 1:12 of at least 3:00  random  32.5 GB/s  errors: 0'
        Format-PCDoctorMemoryTestTime -Seconds 900 | Should -Be '15:00'
        Format-PCDoctorMemoryTestTime -Seconds -3 | Should -Be '0:00'
    }
}

Describe 'Summarising errors' {
    It 'keeps the first errors with hex values, the differing bits and the offset' {
        $faults = @(
            (New-FakeFault 0 'solid ones' $script:AllOnes $script:AllOnesBut4 4096 16 @(4)),
            (New-FakeFault 2 'random' 5 4 8 1 @(0))
        )
        $sample = ConvertTo-PCDoctorMemoryErrorSample -Faults $faults
        $sample.Count | Should -Be 2
        $sample[0].pass | Should -Be 1
        $sample[0].pattern | Should -Be 'solid ones'
        $sample[0].expected | Should -Be '0xFFFFFFFFFFFFFFFF'
        $sample[0].read | Should -Be '0xFFFFFFFFFFFFFFEF'
        $sample[0].differing_bits | Should -Be '0x0000000000000010'
        @($sample[0].bit_numbers) | Should -Be @(4)
        $sample[0].offset | Should -Be 4096
        $sample[1].pass | Should -Be 3
    }

    It 'keeps at most the first 20 (all are counted elsewhere)' {
        $faults = @(1..50 | ForEach-Object { New-FakeFault 0 'random' 0 1 ($_ * 8) 1 @(0) })
        $sample = ConvertTo-PCDoctorMemoryErrorSample -Faults $faults
        $sample.Count | Should -Be 20
        $sample[19].offset | Should -Be 160
        (ConvertTo-PCDoctorMemoryErrorSample -Faults @()).Count | Should -Be 0
    }

    It 'lists the failing bits, most first' {
        $counts = New-Object 'long[]' 64
        $counts[3] = 5
        $counts[40] = 12
        $counts[63] = 5
        $bits = ConvertTo-PCDoctorMemoryErrorBits -Counts $counts
        @($bits | ForEach-Object { $_.bit }) | Should -Be @(40, 3, 63)
        $bits[0].count | Should -Be 12
        (ConvertTo-PCDoctorMemoryErrorBits -Counts (New-Object 'long[]' 64)).Count | Should -Be 0
    }

    It 'builds the manifest record and its verdict' {
        $names = @('solid zeros', 'solid ones', 'random')
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 32GB -AvailableBytes 26GB
        $bitCounts = New-Object 'long[]' 64
        $bitCounts[4] = 3
        $result = [pscustomobject]@{
            PassesCompleted = 1; BytesAtStart = 20GB; BytesAtEnd = 19GB; BytesGivenBack = 1GB; LockedBytesAtStart = 20GB
            Threads = 16; ElapsedSeconds = 100.0; BytesProcessed = 440GB; FaultsTotal = 3; StopReason = $null
            FaultsByPattern = [long[]]@(0, 3, 0); FaultBits = $bitCounts
            Faults = @(New-FakeFault 0 'solid ones' $script:AllOnes $script:AllOnesBut4 64 16 @(4))
        }
        $record = ConvertTo-PCDoctorMemoryTestRecord -Duration Quick -PassesPlanned 1 -Plan $plan -Result $result -PatternNames $names
        $record.duration | Should -Be 'quick'
        $record.min_seconds | Should -BeNullOrEmpty
        $record.finished | Should -BeTrue
        $record.stop_reason | Should -BeNullOrEmpty
        $record.bytes_tested | Should -Be 20GB
        $record.bytes_given_back | Should -Be 1GB
        $record.pages_locked | Should -BeTrue
        $record.speed_gb_per_s | Should -Be 4.4
        $record.errors_total | Should -Be 3
        $record.errors_by_pattern['solid ones'] | Should -Be 3
        $record.errors_by_pattern['random'] | Should -Be 0
        $record.error_bits[0].bit | Should -Be 4
        $record.first_errors[0].offset | Should -Be 64
        $json = ConvertTo-Json -InputObject $record -Depth 8 | ConvertFrom-Json
        $json.errors_by_pattern.'solid ones' | Should -Be 3
        $json.first_errors[0].read | Should -Be '0xFFFFFFFFFFFFFFEF'

        $lines = Format-PCDoctorMemoryTestVerdict -Record $record
        $lines[0] | Should -Match '^ERRORS: 3 read'
        ($lines -join ' ') | Should -Match 'XMP/EXPO'
        ($lines -join ' ') | Should -Match 'solid ones'
        ($lines -join ' ') | Should -Match '1\.0 GB was given back'

        $result.FaultsTotal = 0
        $result.FaultsByPattern = [long[]]@(0, 0, 0)
        $result.StopReason = 'stopped'
        $result.PassesCompleted = 0
        $clean = ConvertTo-PCDoctorMemoryTestRecord -Duration UntilStopped -PassesPlanned 0 -Plan $plan -Result $result -PatternNames $names
        $clean.passes_planned | Should -BeNullOrEmpty
        $clean.finished | Should -BeFalse
        $clean.duration | Should -Be 'until_stopped'
        ((Format-PCDoctorMemoryTestVerdict -Record $clean) -join ' ') | Should -Match 'not one full pass'

        # A full pass over almost nothing (free memory ran out after the plan) is not "no errors".
        $result.PassesCompleted = 1
        $result.BytesAtStart = 64MB
        $tiny = ConvertTo-PCDoctorMemoryTestRecord -Duration Quick -PassesPlanned 1 -Plan $plan -Result $result -PatternNames $names
        $text = (Format-PCDoctorMemoryTestVerdict -Record $tiny) -join ' '
        $text | Should -Match 'too little to tell'
        $text | Should -Not -Match 'No errors'
    }

    It 'records the least time, is finished only once it has run, and calls a short test weak evidence' {
        $names = @('solid zeros', 'random')
        $plan = Get-PCDoctorMemoryTestPlan -TotalBytes 32GB -AvailableBytes 26GB
        $result = [pscustomobject]@{
            PassesCompleted = 19; BytesAtStart = 14GB; BytesAtEnd = 14GB; BytesGivenBack = 0; LockedBytesAtStart = 14GB
            Threads = 16; ElapsedSeconds = 184.2; BytesProcessed = 5000GB; FaultsTotal = 0; StopReason = $null
            FaultsByPattern = [long[]]@(0, 0); FaultBits = (New-Object 'long[]' 64); Faults = @()
        }
        $record = ConvertTo-PCDoctorMemoryTestRecord -Duration Quick -PassesPlanned 1 -MinSeconds 180 -Plan $plan -Result $result -PatternNames $names
        $record.min_seconds | Should -Be 180
        $record.passes_planned | Should -Be 1
        $record.finished | Should -BeTrue
        $text = (Format-PCDoctorMemoryTestVerdict -Record $record) -join ' '
        $text | Should -Match 'No errors: 14\.0 GB tested, 19 full pass\(es\) in 3:04\.'
        $text | Should -Match 'Good evidence'

        # Stopped after one pass and 9.5 s: not finished, and not good evidence.
        $result.PassesCompleted = 1
        $result.ElapsedSeconds = 9.5
        $result.StopReason = 'stopped'
        $short = ConvertTo-PCDoctorMemoryTestRecord -Duration Quick -PassesPlanned 1 -MinSeconds 180 -Plan $plan -Result $result -PatternNames $names
        $short.finished | Should -BeFalse
        $text = (Format-PCDoctorMemoryTestVerdict -Record $short) -join ' '
        $text | Should -Match 'not strong'
        $text | Should -Not -Match 'Good evidence'

        $until = ConvertTo-PCDoctorMemoryTestRecord -Duration UntilStopped -PassesPlanned 0 -MinSeconds 0 -Plan $plan -Result $result -PatternNames $names
        $until.min_seconds | Should -BeNullOrEmpty
    }
}

Describe 'Windows Memory Diagnostic' {
    It 'is mdsched.exe in System32, and the text explains both buttons and where the result goes' {
        Get-PCDoctorMemoryDiagnosticPath | Should -Match 'mdsched\.exe$'
        $text = (Get-PCDoctorMemoryDiagnosticText) -join ' '
        $text | Should -Match 'Restart now and check for problems'
        $text | Should -Match 'the next time I start my computer'
        $text | Should -Match 'Check this PC'
    }
}

Describe 'The compiled memory test' {
    It 'compiles, and a clean area gives no errors' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = Invoke-SmallTest
        $tester.IsFinished | Should -BeTrue
        $tester.ErrorText | Should -BeNullOrEmpty
        $tester.BytesAtStart | Should -Be 128MB
        $tester.PassesCompleted | Should -Be 1
        $tester.FaultsTotal | Should -Be 0
        $tester.Percent | Should -Be 100
        $tester.BytesProcessed | Should -Be (128MB * $tester.StepsPerPass)
        $tester.BytesAllocated | Should -Be 0
        [PCDoctorMemory.Tester]::PatternNames.Count | Should -Be 10
    }

    It 'finds a bit flipped after <name> was written, and reports it exactly' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) -ForEach @(
        @{ name = 'solid ones'; index = 1; offset = 4096; expected = [uint64]'18446744073709551615' }
        @{ name = 'solid zeros'; index = 0; offset = (64MB + 8); expected = [uint64]0 }
        @{ name = 'moving inversions'; index = 8; offset = 1024; expected = [uint64]0 }
        @{ name = 'own address'; index = 6; offset = 800; expected = [uint64]800 }
        # The last word of a chunk, the last word of the area, and values that
        # differ from chunk to chunk (an address fault between two chunks).
        @{ name = 'walking ones'; index = 4; offset = (64MB - 8); expected = [uint64]'9223372036854775808' }
        @{ name = 'walking zeros'; index = 5; offset = (64MB - 8); expected = [uint64]'9223372036854775807' }
        @{ name = 'checkerboard'; index = 2; offset = (64MB - 8); expected = [uint64]'12297829382473034410' }
        @{ name = 'moving inversions'; index = 8; offset = (128MB - 8); expected = [uint64]0 }
        @{ name = 'own address inverse'; index = 7; offset = (64MB + 16); expected = [uint64]'18446744073642442735' }
    ) {
        $tester = Invoke-SmallTest -FaultPattern $index -FaultOffset $offset -FaultMask 16
        $tester.ErrorText | Should -BeNullOrEmpty
        $tester.FaultsTotal | Should -Be 1
        $tester.FaultsByPattern[$index] | Should -Be 1
        $tester.FaultBits[4] | Should -Be 1
        $fault = $tester.Faults[0]
        $fault.Pattern | Should -Be $name
        $fault.Pass | Should -Be 0
        $fault.Offset | Should -Be $offset
        $fault.Expected | Should -Be $expected
        $fault.Differing | Should -Be ([uint64]16)
        @($fault.BitNumbers) | Should -Be @(4)
    }

    It 'finds a flip in the random pattern on its second sweep' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = Invoke-SmallTest -FaultPattern 9 -FaultOffset 123456 -FaultMask $script:TopBit
        $tester.FaultsTotal | Should -Be 1
        $tester.Faults[0].Pattern | Should -Be 'random'
        $tester.Faults[0].Offset | Should -Be 123456
        @($tester.Faults[0].BitNumbers) | Should -Be @(63)
    }

    It 'finds a flip in the random pattern at the very end of the second chunk' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = Invoke-SmallTest -FaultPattern 9 -FaultOffset (128MB - 8) -FaultMask 1
        $tester.FaultsTotal | Should -Be 1
        $tester.Faults[0].Offset | Should -Be (128MB - 8)
        @($tester.Faults[0].BitNumbers) | Should -Be @(0)
    }

    It 'runs whole passes until the least time has run' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = Invoke-SmallTest -MinSeconds 3
        $tester.ErrorText | Should -BeNullOrEmpty
        $tester.StopReason | Should -BeNullOrEmpty
        $tester.ElapsedSeconds | Should -BeGreaterOrEqual 3
        $tester.PassesCompleted | Should -BeGreaterOrEqual 1
        $tester.BytesProcessed | Should -Be (128MB * $tester.StepsPerPass * $tester.PassesCompleted)
        $tester.Percent | Should -Be 100
        $tester.FaultsTotal | Should -Be 0
    }

    It 'never shows less done than before while it runs whole passes for the least time' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        # The old estimate reached 100% when the time was up, then dropped
        # back for the rest of the last pass.
        Initialize-PCDoctorMemoryTester
        $tester = New-Object PCDoctorMemory.Tester ([int64]64MB)
        $tester.TargetBytes = 128MB
        $tester.ReserveBytes = 0
        $tester.BackoffBelowBytes = 0
        $tester.ReleaseUntilBytes = 0
        $tester.Passes = 1
        $tester.MinSeconds = 3
        $tester.Threads = 2
        $tester.Start()
        $seen = New-Object System.Collections.Generic.List[double]
        while (-not $tester.Wait(5)) { $seen.Add($tester.Percent) }
        $seen.Add($tester.Percent)
        $tester.ErrorText | Should -BeNullOrEmpty
        $tester.PassesCompleted | Should -BeGreaterThan 1
        for ($i = 1; $i -lt $seen.Count; $i++) { $seen[$i] | Should -BeGreaterOrEqual $seen[$i - 1] }
        $seen[$seen.Count - 1] | Should -Be 100
    }

    It 'estimates the passes that fit in the least time, so the percentage only goes up' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        Initialize-PCDoctorMemoryTester
        # Standard (3 passes, 15 minutes) at 290 s a pass ends with a fourth
        # pass at 1160 s: it used to show 99.9% at 899 s and 77.5% at 901 s.
        $last = 0.0
        for ($t = 1; $t -le 1160; $t++) {
            $pass = [int][math]::Floor($t / 290.0)
            $percent = [PCDoctorMemory.Tester]::OverallPercent(3, 900.0, [double]$t, [math]::Min($pass, 3), [math]::Min(1.0, $t / 290.0 - [math]::Min($pass, 3)))
            $percent | Should -BeGreaterOrEqual $last
            $last = $percent
        }
        $last | Should -Be 100
        [PCDoctorMemory.Tester]::OverallPercent(3, 900.0, 899.0, 3, 0.1) | Should -BeLessThan 80
        # Passes only, and until stopped (% of this pass), are as before.
        [PCDoctorMemory.Tester]::OverallPercent(3, 0.0, 10.0, 1, 0.5) | Should -Be 50
        [PCDoctorMemory.Tester]::OverallPercent(0, 0.0, 10.0, 4, 0.25) | Should -Be 25
        # A pass longer than the time (a PC with a lot of RAM): the passes decide.
        [PCDoctorMemory.Tester]::OverallPercent(1, 180.0, 300.0, 0, 0.5) | Should -Be 50
    }

    It 'puts the working set limits back as they were' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        Initialize-PCDoctorMemoryTester
        $before = [PCDoctorMemory.Tester]::WorkingSetLimits()
        $tester = Invoke-SmallTest
        $tester.ErrorText | Should -BeNullOrEmpty
        $after = [PCDoctorMemory.Tester]::WorkingSetLimits()
        if ($null -ne $before) {
            # (-1, -1) at the end used to leave the raised minimum in place.
            $after[0] | Should -Be $before[0]
            $after[1] | Should -Be $before[1]
        }
    }

    It 'stops when asked and gives the memory back' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        Initialize-PCDoctorMemoryTester
        $tester = New-Object PCDoctorMemory.Tester ([int64]64MB)
        $tester.TargetBytes = 128MB
        $tester.Passes = 0
        $tester.Start()
        Start-Sleep -Milliseconds 500
        $tester.RequestStop('stopped')
        $tester.Wait(60000) | Should -BeTrue
        $tester.StopReason | Should -Be 'stopped'
        $tester.BytesAllocated | Should -Be 0
    }
}

Describe 'Test-PCDoctorMemory.ps1' {
    It 'writes a run with memory_test and specs.json' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'runs'
        $shell = (Get-Process -Id $PID).Path
        $script = Join-Path $PSScriptRoot '..\Test-PCDoctorMemory.ps1'
        & $shell -NoProfile -ExecutionPolicy Bypass -File $script -Duration Quick -MinSeconds 5 -MaxMegabytes 256 -NonInteractive -OutputDir $out | Out-Host
        $LASTEXITCODE | Should -Be 0
        $folder = Get-ChildItem -LiteralPath $out -Directory | Select-Object -First 1
        $folder.Name | Should -Match '^PCDoctor-memtest-\d{8}-\d{6}$'
        Test-Path -LiteralPath (Join-Path $out ($folder.Name + '.zip')) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $out 'memory-test-progress.txt') | Should -BeFalse
        $manifest = Get-Content -LiteralPath (Join-Path $folder.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $manifest.mode | Should -Be 'memory_test'
        $manifest.label | Should -Be 'Memory test (quick)'
        $manifest.memory_test.bytes_tested | Should -Be 256MB
        # Quick runs whole passes for at least 3 minutes; -MinSeconds 5
        # keeps this test short.
        $manifest.memory_test.passes_completed | Should -BeGreaterOrEqual 1
        $manifest.memory_test.min_seconds | Should -Be 5
        $manifest.memory_test.duration_seconds | Should -BeGreaterOrEqual 5
        $manifest.memory_test.finished | Should -BeTrue
        $manifest.memory_test.errors_total | Should -Be 0
        @($manifest.memory_test.patterns).Count | Should -Be 10
        $specs = Get-Content -LiteralPath (Join-Path $folder.FullName 'specs.json') -Raw | ConvertFrom-Json
        $specs.memory.total_bytes | Should -BeGreaterThan 0
    }
}
