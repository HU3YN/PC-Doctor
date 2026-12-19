# Pester 5 tests for the disk test (PCDoctorDiskTest.psm1 and
# Test-PCDoctorDisk.ps1). Run on Windows:
#   Invoke-Pester collector/tests
# The pure functions run anywhere; the compiled test runs on a 64 MB file in
# Pester's test folder, and the script once on the runner's temp drive.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorDiskTest.psm1') -Force -DisableNameChecking

    function New-FakeResult([string]$Name, [int]$Block, [int]$Threads, [bool]$Write, [bool]$Random, [double]$Mbps) {
        # As the C# TestResult gives them.
        [pscustomobject]@{
            Name = $Name; BlockBytes = $Block; Threads = $Threads; Write = $Write; Random = $Random
            Seconds = 10.004; Ios = [int64]1000; Bytes = [int64]1000 * $Block; MegabytesPerSecond = $Mbps
            Iops = 1234.56; LatencyMedianMs = 0.0812345; LatencyP99Ms = 0.25; LatencyMaxMs = 3.5; Completed = $true
        }
    }

    function New-SmallTester([string]$Base, [int]$Seconds = 1, [bool]$Qd32 = $false) {
        Initialize-PCDoctorDiskTester
        $tester = New-Object PCDoctorDisk.Tester
        $tester.Folder = Join-Path $Base ('PCDoctor-disktest-' + [guid]::NewGuid().ToString('N'))
        $tester.FileBytes = 64MB
        $tester.SecondsPerTest = $Seconds
        $tester.QueueDepth32 = $Qd32
        return $tester
    }
}

Describe 'Choosing the drive' {
    It 'takes C, c:, C:\ and refuses anything else' {
        ConvertTo-PCDoctorDiskTestLetter -Drive 'C' | Should -Be 'C'
        ConvertTo-PCDoctorDiskTestLetter -Drive ' d: ' | Should -Be 'D'
        ConvertTo-PCDoctorDiskTestLetter -Drive 'e:\' | Should -Be 'E'
        foreach ($bad in @('', 'CD', 'C:\Windows', '\\server\share', '1', 'C:/', '..')) {
            ConvertTo-PCDoctorDiskTestLetter -Drive $bad | Should -BeNullOrEmpty
        }
    }

    It 'needs three times the file plus 5 GB free, in 64-bit numbers' {
        $space = Get-PCDoctorDiskTestSpace -FreeBytes 8GB -FileBytes 1GB
        $space.needed_bytes | Should -Be ([int64]8GB)
        $space.enough | Should -BeTrue
        (Get-PCDoctorDiskTestSpace -FreeBytes (8GB - 1) -FileBytes 1GB).enough | Should -BeFalse
        # 64 GB file: 197 GB needed, past Int32.
        (Get-PCDoctorDiskTestSpace -FreeBytes 100GB -FileBytes 64GB).needed_bytes | Should -Be ([int64]197GB)
        (Get-PCDoctorDiskTestSpace -FreeBytes 100GB -FileBytes 64GB).enough | Should -BeFalse
    }

    It 'tests fixed and USB drives only' {
        Test-PCDoctorDiskTestDriveType -DriveType 'Fixed' -FileSystem 'NTFS' | Should -BeNullOrEmpty
        Test-PCDoctorDiskTestDriveType -DriveType 'Removable' -FileSystem 'exFAT' | Should -BeNullOrEmpty
        Test-PCDoctorDiskTestDriveType -DriveType 'Network' -FileSystem 'NTFS' | Should -Match 'network'
        Test-PCDoctorDiskTestDriveType -DriveType 'CDRom' -FileSystem 'UDF' | Should -Match 'CD'
        Test-PCDoctorDiskTestDriveType -DriveType 'Fixed' -FileSystem '' | Should -Match 'file system'
    }

    It 'makes a new folder name at the root and recognises only its own names' {
        $folder = Get-PCDoctorDiskTestFolder -Letter 'D'
        $folder | Should -Match '^D:\\PCDoctor-disktest-[0-9a-f]{32}$'
        Test-PCDoctorDiskTestFolderName -Name (Split-Path -Leaf $folder) | Should -BeTrue
        Test-PCDoctorDiskTestFolderName -Name 'PCDoctor-disktest-abc' | Should -BeFalse
        Test-PCDoctorDiskTestFolderName -Name ('PCDoctor-disktest-' + ('A' * 32)) | Should -BeFalse
        Test-PCDoctorDiskTestFolderName -Name 'Users' | Should -BeFalse
    }

    It 'lists six tests, or four without QD32' {
        (Get-PCDoctorDiskTestList).Count | Should -Be 6
        $short = Get-PCDoctorDiskTestList -NoQueueDepth32
        $short.Count | Should -Be 4
        @($short | ForEach-Object { $_.name }) -join ',' | Should -Be 'seq_read,seq_write,rand_read_qd1,rand_write_qd1'
    }
}

Describe 'Remove-PCDoctorDiskTestLeftovers' {
    It 'removes only empty folders with the test''s own name' {
        $root = Join-Path $TestDrive 'root'
        $empty = Join-Path $root ('PCDoctor-disktest-' + [guid]::NewGuid().ToString('N'))
        $full = Join-Path $root ('PCDoctor-disktest-' + [guid]::NewGuid().ToString('N'))
        $other = Join-Path $root 'PCDoctor-disktest-mine'
        foreach ($path in @($empty, $full, $other)) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
        Set-Content -LiteralPath (Join-Path $full 'keep.txt') -Value 'x'
        Remove-PCDoctorDiskTestLeftovers -Root $root | Should -Be 1
        Test-Path -LiteralPath $empty | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $full 'keep.txt') | Should -BeTrue
        Test-Path -LiteralPath $other | Should -BeTrue
        Remove-PCDoctorDiskTestLeftovers -Root (Join-Path $TestDrive 'not-there') | Should -Be 0
    }
}

Describe 'The record' {
    It 'finds the disk that holds the drive letter' {
        $disks = [ordered]@{
            physical_disks = @(
                [ordered]@{ name = 'Samsung SSD 980'; media_type = 'SSD'; bus_type = 'NVMe'; health_status = 'Healthy'; number = 1; reliability = [ordered]@{ temperature_c = 41; wear_pct = 3; power_on_hours = 900; read_errors_uncorrected = 0; write_errors_uncorrected = 0 } }
                [ordered]@{ name = 'WDC WD10EZEX'; media_type = 'HDD'; bus_type = 'SATA'; health_status = 'Healthy'; number = 0; reliability = $null }
            )
            volumes        = @(
                [ordered]@{ drive_letter = 'C'; file_system = 'NTFS'; disk_number = 1 }
                [ordered]@{ drive_letter = 'D'; file_system = 'NTFS'; disk_number = 0 }
                [ordered]@{ drive_letter = 'E'; file_system = 'NTFS'; disk_number = $null }
            )
        }
        (Select-PCDoctorDiskTestDisk -Disks $disks -Letter 'C').disk.name | Should -Be 'Samsung SSD 980'
        (Select-PCDoctorDiskTestDisk -Disks $disks -Letter 'D').disk.media_type | Should -Be 'HDD'
        $e = Select-PCDoctorDiskTestDisk -Disks $disks -Letter 'E'
        $e.volume.drive_letter | Should -Be 'E'
        $e.disk | Should -BeNullOrEmpty
        (Select-PCDoctorDiskTestDisk -Disks $disks -Letter 'Z').volume | Should -BeNullOrEmpty
    }

    It 'builds disk_test with every planned test, the drive and its health' {
        $selected = [ordered]@{
            volume = [ordered]@{ drive_letter = 'C'; file_system = 'NTFS'; disk_number = 1 }
            disk   = [ordered]@{ name = 'Samsung SSD 980'; media_type = 'SSD'; bus_type = 'NVMe'; health_status = 'Healthy'; number = 1; reliability = [ordered]@{ temperature_c = 41; wear_pct = 3; power_on_hours = 900; read_errors_uncorrected = 0; write_errors_uncorrected = 0 } }
        }
        $tester = [pscustomobject]@{
            Results                   = @((New-FakeResult 'seq_read' 1048576 1 $false $false 3456.789), (New-FakeResult 'rand_read_qd1' 4096 1 $false $true 55.5))
            ErrorText                 = $null; ErrorCode = 0; ErrorTest = $null; StopReason = $null
            VerifyErrors              = [int64]0; FirstVerifyErrorOffset = [int64]-1
            PrepareSeconds            = 0.71; PrepareMegabytesPerSecond = 1512.34; PrepareCompleted = $true
            FolderCreated             = $true; FolderRemoved = $true
        }
        $planned = @((Get-PCDoctorDiskTestList) | ForEach-Object { [string]$_.name })
        $record = ConvertTo-PCDoctorDiskTestRecord -Letter 'C' -FileBytes 1GB -SecondsPerTest 10 -Planned $planned `
            -Tester $tester -Selected $selected -FreeBytesBefore 300GB
        $record.drive_letter | Should -Be 'C'
        $record.file_bytes | Should -Be ([int64]1GB)
        $record.media_type | Should -Be 'SSD'
        $record.bus_type | Should -Be 'NVMe'
        $record.disk_number | Should -Be 1
        $record.free_bytes_before | Should -Be ([int64]300GB)
        @($record.results.Keys).Count | Should -Be 6
        $record.results['seq_read'].mb_per_s | Should -Be 3456.8
        $record.results['seq_read'].queue_depth | Should -Be 1
        $record.results['rand_read_qd1'].latency_median_ms | Should -Be 0.081
        $record.results['rand_read_qd1'].iops | Should -Be 1235
        $record.results['seq_write'] | Should -BeNullOrEmpty
        $record.verify_errors | Should -Be 0
        $record.first_verify_error_offset | Should -BeNullOrEmpty
        $record.io_error | Should -BeNullOrEmpty
        $record.cleaned_up | Should -BeTrue
        $record.health.temperature_c | Should -Be 41
        $record.health.wear_pct | Should -Be 3

        $lines = Format-PCDoctorDiskTestTable -Record $record
        $lines[1] | Should -Match '^Sequential read \(1 MiB\)\s+3456\.8\s+1235\s+0\.081\s+0\.250$'
        ($lines -join "`n") | Should -Match 'Sequential write \(1 MiB\)\s+not run'
        (Format-PCDoctorDiskTestVerdict -Record $record)[0] | Should -Match 'No read or write errors'

        # The JSON is the same in any culture (decimal point, not comma).
        $old = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]'de-DE'
            $json = ConvertTo-Json -InputObject $record -Depth 8
            $json | Should -Match '"mb_per_s":\s+3456\.8'
            (Format-PCDoctorDiskTestTable -Record $record)[1] | Should -Match '3456\.8'
        } finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $old }
    }

    It 'records an I/O error and wrong data, and says so' {
        $tester = [pscustomobject]@{
            Results = @(); ErrorText = 'A read failed: Data error (cyclic redundancy check). (Windows error 23)'; ErrorCode = 23
            ErrorTest = 'seq_read'; StopReason = 'error'; VerifyErrors = [int64]2; FirstVerifyErrorOffset = [int64]12288
            PrepareSeconds = 1; PrepareMegabytesPerSecond = 100; PrepareCompleted = $true; FolderCreated = $true; FolderRemoved = $false
        }
        $record = ConvertTo-PCDoctorDiskTestRecord -Letter 'D' -FileBytes 64MB -SecondsPerTest 2 -Planned @('seq_read') -Tester $tester -Selected $null -FreeBytesBefore 0
        $record.io_error.code | Should -Be 23
        $record.io_error.test | Should -Be 'seq_read'
        $record.stop_reason | Should -Be 'error'
        $record.verify_errors | Should -Be 2
        $record.first_verify_error_offset | Should -Be 12288
        $record.cleaned_up | Should -BeFalse
        $record.media_type | Should -BeNullOrEmpty
        $record.health | Should -BeNullOrEmpty
        $verdict = (Format-PCDoctorDiskTestVerdict -Record $record) -join "`n"
        $verdict | Should -Match 'DATA ERRORS: 2'
        $verdict | Should -Match 'cyclic redundancy'
        $verdict | Should -Match 'could not be removed'
    }

    It 'records the drive''s BitLocker state before and after, and warns while it converts' {
        # Get-PCDoctorBitLocker's answer: only the tested drive is kept, and
        # only its protection, conversion and progress.
        $bitLocker = [ordered]@{
            source = 'wmi'
            drives = @(
                [ordered]@{ drive = 'D:'; system = $false; encrypted = $false; protection = 'off'; conversion = 'decrypted'; percent_encrypted = 0 },
                [ordered]@{ drive = 'C:'; system = $true; encrypted = $true; protection = 'suspended'; conversion = 'decrypting'; percent_encrypted = 36 }
            )
        }
        $state = Select-PCDoctorDiskTestBitLocker -BitLocker $bitLocker -Letter 'C'
        @($state.Keys) | Should -Be @('protection', 'conversion', 'percent_encrypted')
        $state.conversion | Should -Be 'decrypting'
        $state.percent_encrypted | Should -Be 36
        (Select-PCDoctorDiskTestBitLocker -BitLocker $bitLocker -Letter 'E') | Should -BeNullOrEmpty
        (Select-PCDoctorDiskTestBitLocker -BitLocker $null -Letter 'C') | Should -BeNullOrEmpty

        Format-PCDoctorDiskTestBitLocker -State $state -Letter 'C' |
            Should -Be 'BitLocker is decrypting C: (36% still encrypted). The drive is busy, so the speeds will be lower than normal. Test again when BitLocker has finished.'
        $encrypting = [ordered]@{ protection = 'on'; conversion = 'encrypting'; percent_encrypted = 40 }
        Format-PCDoctorDiskTestBitLocker -State $encrypting -Letter 'C' | Should -Match '^BitLocker is encrypting C: \(40% done\)\.'
        $done = [ordered]@{ protection = 'on'; conversion = 'encrypted'; percent_encrypted = 100 }
        (Format-PCDoctorDiskTestBitLocker -State $done -Letter 'C') | Should -BeNullOrEmpty
        (Format-PCDoctorDiskTestBitLocker -State $null -Letter 'C') | Should -BeNullOrEmpty

        $tester = [pscustomobject]@{
            Results = @(); ErrorText = $null; ErrorCode = 0; ErrorTest = $null; StopReason = $null; VerifyErrors = [int64]0
            FirstVerifyErrorOffset = [int64]-1; PrepareSeconds = 1; PrepareMegabytesPerSecond = 100; PrepareCompleted = $true
            FolderCreated = $true; FolderRemoved = $true
        }
        $record = ConvertTo-PCDoctorDiskTestRecord -Letter 'C' -FileBytes 64MB -SecondsPerTest 2 -Planned @('seq_read') -Tester $tester `
            -Selected $null -FreeBytesBefore 0 -BitLockerStart $done -BitLockerEnd $state
        $record.bitlocker_start.conversion | Should -Be 'encrypted'
        $record.bitlocker_end.conversion | Should -Be 'decrypting'
        $json = ConvertTo-Json -InputObject $record -Depth 8
        $json | Should -Match '"percent_encrypted":\s+36'
        $plain = ConvertTo-PCDoctorDiskTestRecord -Letter 'C' -FileBytes 64MB -SecondsPerTest 2 -Planned @('seq_read') -Tester $tester -Selected $null -FreeBytesBefore 0
        $plain.Contains('bitlocker_start') | Should -BeTrue
        $plain.bitlocker_start | Should -BeNullOrEmpty
    }

    It 'shows progress in one line' {
        Format-PCDoctorDiskTestProgress -Percent 42.7 -Phase 'testing' -Label 'Random read 4 KiB, QD1' -MegabytesPerSecond 61.4 |
            Should -Be '   42%  Random read 4 KiB, QD1  61 MB/s'
        Format-PCDoctorDiskTestProgress -Percent 3 -Phase 'preparing' -Label '' -MegabytesPerSecond 900 | Should -Match 'Writing the test file'
    }
}

Describe 'The compiled disk test' {
    It 'compiles, runs every test on a 64 MB file and leaves nothing behind' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = New-SmallTester -Base $TestDrive -Seconds 1 -Qd32 $true
        $tester.Start()
        $tester.Wait(300000) | Should -BeTrue
        $tester.ErrorText | Should -BeNullOrEmpty
        $tester.StopReason | Should -BeNullOrEmpty
        $tester.PrepareCompleted | Should -BeTrue
        $tester.VerifyErrors | Should -Be 0
        $results = @($tester.Results)
        $results.Count | Should -Be 6
        foreach ($result in $results) {
            $result.Ios | Should -BeGreaterThan 0
            $result.MegabytesPerSecond | Should -BeGreaterThan 0
            $result.LatencyMedianMs | Should -BeGreaterThan 0
            $result.LatencyP99Ms | Should -BeGreaterOrEqual $result.LatencyMedianMs
            $result.Completed | Should -BeTrue
        }
        ($results | Where-Object { $_.Name -eq 'rand_read_qd32' }).Threads | Should -Be 32
        $tester.FolderRemoved | Should -BeTrue
        Test-Path -LiteralPath $tester.Folder | Should -BeFalse
    }

    It 'finds a block that reads back with the wrong data' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = New-SmallTester -Base $TestDrive -Seconds 1
        $tester.CorruptPage = 3
        $tester.Start()
        $tester.Wait(300000) | Should -BeTrue
        $tester.VerifyErrors | Should -BeGreaterThan 0
        $tester.FirstVerifyErrorOffset | Should -Be (3 * 4096)
        $tester.FirstVerifyErrorTest | Should -Be 'seq_read'
        Test-Path -LiteralPath $tester.Folder | Should -BeFalse
    }

    It 'stops when asked and deletes its file' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = New-SmallTester -Base $TestDrive -Seconds 30
        $tester.Start()
        $deadline = (Get-Date).AddSeconds(60)
        while ($tester.Phase -ne 'testing' -and -not $tester.IsFinished -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 50 }
        Test-Path -LiteralPath $tester.FilePath | Should -BeTrue
        $tester.RequestStop('stopped')
        $tester.Wait(60000) | Should -BeTrue
        $tester.StopReason | Should -Be 'stopped'
        Test-Path -LiteralPath $tester.FilePath | Should -BeFalse
        Test-Path -LiteralPath $tester.Folder | Should -BeFalse
    }

    It 'never opens a folder or file that is already there' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $tester = New-SmallTester -Base $TestDrive
        New-Item -ItemType Directory -Path $tester.Folder | Out-Null
        $mine = Join-Path $tester.Folder 'pcdoctor-disktest.dat'
        Set-Content -LiteralPath $mine -Value 'not the test''s'
        $tester.Start()
        $tester.Wait(60000) | Should -BeTrue
        $tester.StopReason | Should -Be 'error'
        $tester.ErrorText | Should -Match 'test folder'
        $tester.FolderCreated | Should -BeFalse
        Get-Content -LiteralPath $mine | Should -Be 'not the test''s'
    }
}

Describe 'Test-PCDoctorDisk.ps1' {
    It 'writes a run with disk_test, specs.json and disks.json (64 MB on the temp drive)' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $letter = ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetTempPath())).Substring(0, 1)
        $free = (New-Object System.IO.DriveInfo ($letter + ':\')).AvailableFreeSpace
        if ($free -lt (3 * 64MB + 5GB)) { Set-ItResult -Skipped -Because "only $free bytes free on $($letter):"; return }
        $out = Join-Path $TestDrive 'runs'
        $shell = (Get-Process -Id $PID).Path
        $script = Join-Path $PSScriptRoot '..\Test-PCDoctorDisk.ps1'
        & $shell -NoProfile -ExecutionPolicy Bypass -File $script -Drive $letter -SizeMB 64 -Seconds 2 -NonInteractive -OutputDir $out | Out-Host
        $LASTEXITCODE | Should -Be 0
        $folder = Get-ChildItem -LiteralPath $out -Directory | Select-Object -First 1
        $folder.Name | Should -Match '^PCDoctor-disktest-\d{8}-\d{6}$'
        Test-Path -LiteralPath (Join-Path $out ($folder.Name + '.zip')) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $out 'disk-test-progress.txt') | Should -BeFalse
        $manifest = Get-Content -LiteralPath (Join-Path $folder.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $manifest.mode | Should -Be 'disk_test'
        $manifest.label | Should -Be "Disk test ($($letter.ToUpperInvariant()):)"
        $manifest.disk_test.drive_letter | Should -Be $letter.ToUpperInvariant()
        $manifest.disk_test.file_bytes | Should -Be 64MB
        $manifest.disk_test.verify_errors | Should -Be 0
        $manifest.disk_test.cleaned_up | Should -BeTrue
        $manifest.disk_test.results.seq_read.mb_per_s | Should -BeGreaterThan 0
        $manifest.disk_test.results.rand_write_qd32.iops | Should -BeGreaterThan 0
        Test-Path -LiteralPath (Join-Path $folder.FullName 'disks.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $folder.FullName 'specs.json') | Should -BeTrue
        @(Get-ChildItem -LiteralPath ($letter + ':\') -Directory -Force -Filter 'PCDoctor-disktest-*').Count | Should -Be 0
    }
}
