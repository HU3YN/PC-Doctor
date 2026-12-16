# Pester 5 tests for the laptop battery report (PCDoctorBattery.psm1). Run on
# Windows:
#   Invoke-Pester collector/tests
# CI runners are desktops without a battery, so these test the parser on
# sample XML written by hand after the structure of
# "powercfg /batteryreport /xml" and the "no battery" path. Only a real
# laptop shows that the names match every Windows version.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorBattery.psm1') -Force -DisableNameChecking

    # Fourteen history periods: weekly, then daily, falling from 57000 to
    # 41000 mWh against 57000 design, with a jump back up in the middle
    # (a recalibration).
    function New-SampleHistory {
        $full = @(57000, 56200, 55100, 54000, 52800, 51900, 55000, 50500, 49200, 47900, 46100, 44800, 42500, 41000)
        $lines = New-Object System.Collections.Generic.List[string]
        $start = [datetime]'2026-06-01'
        for ($i = 0; $i -lt $full.Count; $i++) {
            $from = $start.AddDays(7 * $i).ToString('yyyy-MM-ddTHH:mm:ss')
            $to = $start.AddDays(7 * $i + 7).ToString('yyyy-MM-ddTHH:mm:ss')
            $lines.Add(('    <HistoryEntry LocalStartDate="{0}" StartDate="{0}" LocalEndDate="{1}" EndDate="{1}" DesignCapacity="57000" FullChargeCapacity="{2}" CycleCount="{3}" ActiveAcTime="PT10H" CsAcTime="PT0S" ActiveDcTime="PT2H" CsDcTime="PT0S" ActiveDcEnergy="20000" CsDcEnergy="0" />' -f $from, $to, $full[$i], (300 + 5 * $i)))
        }
        return ($lines -join "`n")
    }

    $script:SampleXml = @"
<?xml version="1.0" encoding="utf-8"?>
<BatteryReport xmlns="http://schemas.microsoft.com/battery/2012">
  <ReportInformation>
    <ReportVersion>1</ReportVersion>
    <ReportGuid>{8c3e5c63-0000-4000-8000-000000000000}</ReportGuid>
    <ReportStartDate>2026-06-01T00:00:00</ReportStartDate>
    <LocalReportStartDate>2026-06-01T01:00:00</LocalReportStartDate>
    <ScanTime>2026-12-15T09:30:00</ScanTime>
    <LocalScanTime>2026-12-15T10:30:00</LocalScanTime>
    <UtcOffset>PT1H</UtcOffset>
  </ReportInformation>
  <SystemInformation>
    <ComputerName>JOHNS-LAPTOP</ComputerName>
    <SystemManufacturer>Dell Inc.</SystemManufacturer>
    <SystemProductName>Latitude 5420</SystemProductName>
    <BIOSDate>01/01/2024</BIOSDate>
    <BIOSVersion>1.30.0</BIOSVersion>
    <OSBuild>22631.1.amd64fre.ni_release.220506-1250</OSBuild>
    <PlatformRole>Mobile</PlatformRole>
    <ConnectedStandby>1</ConnectedStandby>
  </SystemInformation>
  <Batteries>
    <Battery>
      <Id>DELL 1VX1H93</Id>
      <Manufacturer>SMP</Manufacturer>
      <SerialNumber>4711</SerialNumber>
      <ManufactureDate />
      <Chemistry>LiP</Chemistry>
      <LongTerm>1</LongTerm>
      <RelativeCapacity>0</RelativeCapacity>
      <DesignCapacity>57000</DesignCapacity>
      <FullChargeCapacity>41000</FullChargeCapacity>
      <CycleCount>412</CycleCount>
    </Battery>
  </Batteries>
  <RecentUsage>
    <UsageEntry Timestamp="2026-12-12T08:00:00" LocalTimestamp="2026-12-12T09:00:00" Ac="1" EntryType="Active" ChargeCapacity="41000" FullChargeCapacity="41000" IsNextOnBattery="0" />
    <UsageEntry Timestamp="2026-12-12T12:00:00" LocalTimestamp="2026-12-12T13:00:00" Ac="0" EntryType="Active" ChargeCapacity="40000" FullChargeCapacity="41000" IsNextOnBattery="0" />
    <UsageEntry Timestamp="2026-12-12T14:00:00" LocalTimestamp="2026-12-12T15:00:00" Ac="0" EntryType="Suspend" ChargeCapacity="12000" FullChargeCapacity="41000" IsNextOnBattery="0" />
    <UsageEntry Timestamp="2026-12-13T08:00:00" LocalTimestamp="2026-12-13T09:00:00" Ac="0" EntryType="ConnectedStandby" ChargeCapacity="11000" FullChargeCapacity="41000" IsNextOnBattery="0" />
    <UsageEntry Timestamp="2026-12-15T09:30:00" LocalTimestamp="2026-12-15T10:30:00" Ac="1" EntryType="ReportGenerated" ChargeCapacity="30000" FullChargeCapacity="41000" IsNextOnBattery="0" />
  </RecentUsage>
  <History>
$(New-SampleHistory)
  </History>
  <RuntimeEstimates>
    <FullChargeCapacity>
      <ActiveRuntime>PT2H40M</ActiveRuntime>
      <ConnectedStandbyRuntime>P2DT4H</ConnectedStandbyRuntime>
    </FullChargeCapacity>
    <DesignCapacity>
      <ActiveRuntime>PT3H45M</ActiveRuntime>
      <ConnectedStandbyRuntime>P3DT2H</ConnectedStandbyRuntime>
    </DesignCapacity>
  </RuntimeEstimates>
  <BatteryLifeEstimates>
    <BatteryLifeEstimate LocalStartDate="2026-12-07T01:00:00" StartDate="2026-12-07T00:00:00" LocalEndDate="2026-12-14T01:00:00" EndDate="2026-12-14T00:00:00">
      <FullChargeCapacity ActiveRuntime="PT2H10M" ConnectedStandbyRuntime="PT40H" />
      <DesignCapacity ActiveRuntime="PT3H" ConnectedStandbyRuntime="PT56H" />
    </BatteryLifeEstimate>
    <BatteryLifeEstimate LocalStartDate="2026-12-14T01:00:00" StartDate="2026-12-14T00:00:00" LocalEndDate="2026-12-15T01:00:00" EndDate="2026-12-15T00:00:00">
      <FullChargeCapacity ActiveRuntime="PT0S" ConnectedStandbyRuntime="PT0S" />
      <DesignCapacity ActiveRuntime="PT0S" ConnectedStandbyRuntime="PT0S" />
    </BatteryLifeEstimate>
  </BatteryLifeEstimates>
</BatteryReport>
"@

    $script:NoBatteryXml = @'
<?xml version="1.0" encoding="utf-8"?>
<BatteryReport xmlns="http://schemas.microsoft.com/battery/2012">
  <ReportInformation><ScanTime>2026-12-15T09:30:00</ScanTime></ReportInformation>
  <SystemInformation><ComputerName>DESKTOP-1</ComputerName></SystemInformation>
  <Batteries />
  <RecentUsage />
  <History />
</BatteryReport>
'@
}

Describe 'ConvertFrom-PCDoctorBatteryReportXml' {
    BeforeAll { $script:report = ConvertFrom-PCDoctorBatteryReportXml -Xml $script:SampleXml }

    It 'reads the battery facts' {
        $script:report.error | Should -BeNullOrEmpty
        $script:report.design_capacity_mwh | Should -Be 57000
        $script:report.full_charge_capacity_mwh | Should -Be 41000
        $script:report.cycle_count | Should -Be 412
        $script:report.chemistry | Should -Be 'LiP'
        $script:report.report_time | Should -Be '2026-12-15T09:30:00Z'
        @($script:report.batteries).Count | Should -Be 1
        $script:report.batteries[0].model | Should -Be 'DELL 1VX1H93'
        $script:report.batteries[0].manufacturer | Should -Be 'SMP'
    }

    It 'keeps the last 12 history periods, oldest first, and the very first one' {
        $script:report.capacity_history_periods | Should -Be 14
        @($script:report.capacity_history).Count | Should -Be 12
        $script:report.capacity_history[0].full_charge_capacity_mwh | Should -Be 55100
        $script:report.capacity_history[11].full_charge_capacity_mwh | Should -Be 41000
        $script:report.capacity_history[11].start | Should -Be '2026-08-31'
        $script:report.capacity_history[0].design_capacity_mwh | Should -Be 57000
        $script:report.capacity_history_first.full_charge_capacity_mwh | Should -Be 57000
        $script:report.capacity_history_first.start | Should -Be '2026-06-01'
    }

    It 'takes the latest period with an estimate, and the one since install' {
        $script:report.life_estimate.active_seconds_full_charge | Should -Be 7800
        $script:report.life_estimate.active_seconds_design | Should -Be 10800
        $script:report.life_estimate.standby_seconds_full_charge | Should -Be 144000
        $script:report.life_estimate.period_end | Should -Be '2026-12-14'
        $script:report.life_estimate_since_install.active_seconds_full_charge | Should -Be 9600
        $script:report.life_estimate_since_install.active_seconds_design | Should -Be 13500
        $script:report.life_estimate_since_install.standby_seconds_design | Should -Be 266400
    }

    It 'counts recent usage without anything else' {
        $usage = $script:report.recent_usage
        $usage.entries | Should -Be 5
        $usage.on_battery | Should -Be 3
        $usage.on_ac | Should -Be 2
        $usage.active | Should -Be 2
        $usage.active_on_battery | Should -Be 1
        $usage.sleep | Should -Be 2
        $usage.other | Should -Be 1
        $usage.first_day | Should -Be '2026-12-12'
        $usage.last_day | Should -Be '2026-12-15'
    }

    It 'never keeps the serial number or the computer name' {
        $json = ConvertTo-Json -InputObject $script:report -Depth 8
        $json | Should -Not -Match '4711'
        $json | Should -Not -Match 'JOHNS-LAPTOP'
        $json | Should -Not -Match 'Latitude'
        $json | Should -Not -Match '1\.30\.0'
    }

    It 'masks a serial number that is part of the name' {
        $xml = $script:SampleXml.Replace('<Id>DELL 1VX1H93</Id>', '<Id>DELL 4711-AB</Id>').Replace('<SerialNumber>4711</SerialNumber>', '<SerialNumber>4711-AB</SerialNumber>')
        $other = ConvertFrom-PCDoctorBatteryReportXml -Xml $xml
        $other.batteries[0].model | Should -Be 'DELL <serial>'
    }

    It 'writes JSON with arrays for the lists' {
        $back = ConvertTo-Json -InputObject $script:report -Depth 8 | ConvertFrom-Json
        @($back.capacity_history).Count | Should -Be 12
        $back.batteries[0].cycle_count | Should -Be 412
    }
}

Describe 'Battery report edge cases' {
    It 'gives $null when the report lists no battery (a desktop)' {
        ConvertFrom-PCDoctorBatteryReportXml -Xml $script:NoBatteryXml | Should -BeNullOrEmpty
    }

    It 'refuses a DTD' {
        $evil = '<?xml version="1.0"?><!DOCTYPE r [<!ENTITY a "aaaaaaaaaa">]><BatteryReport><Batteries><Battery><DesignCapacity>&a;</DesignCapacity></Battery></Batteries></BatteryReport>'
        $result = ConvertFrom-PCDoctorBatteryReportXml -Xml $evil
        $result.error | Should -Match 'XML'
        $result.design_capacity_mwh | Should -BeNullOrEmpty
    }

    It 'says so for broken or empty XML' {
        (ConvertFrom-PCDoctorBatteryReportXml -Xml '<BatteryReport><Batteries>').error | Should -Match 'XML'
        (ConvertFrom-PCDoctorBatteryReportXml -Xml '').error | Should -Match 'empty'
    }

    It 'reads child elements and attributes alike, in any case, with no namespace' {
        $xml = '<batteryreport><batteries><battery id="X1" manufacturer="LGC" chemistry="LION" designcapacity="50000" fullchargecapacity="45000" cyclecount="0" /></batteries></batteryreport>'
        $result = ConvertFrom-PCDoctorBatteryReportXml -Xml $xml
        $result.design_capacity_mwh | Should -Be 50000
        $result.full_charge_capacity_mwh | Should -Be 45000
        $result.cycle_count | Should -BeNullOrEmpty
        $result.batteries[0].model | Should -Be 'X1'
        @($result.capacity_history).Count | Should -Be 0
        $result.recent_usage | Should -BeNullOrEmpty
        $result.life_estimate | Should -BeNullOrEmpty
    }

    It 'adds up two batteries and keeps the higher cycle count' {
        $xml = '<BatteryReport><Batteries><Battery><Id>Front</Id><DesignCapacity>24000</DesignCapacity><FullChargeCapacity>20000</FullChargeCapacity><CycleCount>100</CycleCount></Battery><Battery><Id>Rear</Id><DesignCapacity>48000</DesignCapacity><FullChargeCapacity>30000</FullChargeCapacity><CycleCount>350</CycleCount></Battery></Batteries></BatteryReport>'
        $result = ConvertFrom-PCDoctorBatteryReportXml -Xml $xml
        $result.design_capacity_mwh | Should -Be 72000
        $result.full_charge_capacity_mwh | Should -Be 50000
        $result.cycle_count | Should -Be 350
        @($result.batteries).Count | Should -Be 2
    }
}

Describe 'Battery report number parsing' {
    It 'reads capacities, grouped or not, and drops nonsense' {
        ConvertTo-PCDoctorBatteryMwh '56000' | Should -Be 56000
        ConvertTo-PCDoctorBatteryMwh ' 56,000 ' | Should -Be 56000
        ConvertTo-PCDoctorBatteryMwh '56.000' | Should -Be 56000
        ConvertTo-PCDoctorBatteryMwh '0' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatteryMwh '-1' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatteryMwh '99999999999' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatteryMwh 'abc' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatteryMwh $null | Should -BeNullOrEmpty
        (ConvertTo-PCDoctorBatteryMwh '56000').GetType().Name | Should -Be 'Int64'
    }

    It 'reads durations' {
        ConvertTo-PCDoctorBatterySeconds 'PT3H25M10S' | Should -Be 12310
        ConvertTo-PCDoctorBatterySeconds 'P1DT2H' | Should -Be 93600
        ConvertTo-PCDoctorBatterySeconds '02:30:00' | Should -Be 9000
        ConvertTo-PCDoctorBatterySeconds 'PT0S' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatterySeconds 'P400D' | Should -BeNullOrEmpty
        ConvertTo-PCDoctorBatterySeconds 'soon' | Should -BeNullOrEmpty
    }

    It 'does not depend on the culture' {
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
            $result = ConvertFrom-PCDoctorBatteryReportXml -Xml $script:SampleXml
            $result.full_charge_capacity_mwh | Should -Be 41000
            $result.report_time | Should -Be '2026-12-15T09:30:00Z'
            $result.capacity_history[0].start | Should -Be '2026-06-15'
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved
        }
    }
}

Describe 'ConvertFrom-PCDoctorBatteryReportFile' {
    It 'reads a UTF-16 file and refuses a huge one' {
        $folder = Join-Path ([System.IO.Path]::GetTempPath()) ('pcdoctor-battery-test-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        try {
            $file = Join-Path $folder 'report.xml'
            [System.IO.File]::WriteAllText($file, $script:SampleXml.Replace('utf-8', 'utf-16'), [System.Text.Encoding]::Unicode)
            (ConvertFrom-PCDoctorBatteryReportFile -Path $file).cycle_count | Should -Be 412
            $big = Join-Path $folder 'big.xml'
            $stream = [System.IO.File]::Create($big)
            try { $stream.SetLength(17MB) } finally { $stream.Dispose() }
            (ConvertFrom-PCDoctorBatteryReportFile -Path $big).error | Should -Match 'too big'
        } finally {
            Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
