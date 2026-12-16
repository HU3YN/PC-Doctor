# Pester 5 tests for the network test (PCDoctorNetworkTest.psm1 and
# Test-PCDoctorNetwork.ps1). Run on Windows:
#   Invoke-Pester collector/tests
# The parsers and statistics run on sample text. The short real run at the
# end works with or without a router: a CI runner may have no gateway that
# answers, and its cloud network may drop pings to the internet.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorCollector.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\PCDoctorNetworkTest.psm1') -Force -DisableNameChecking

    # Windows 11 24H2, English. The SSID, BSSID, MAC and profile are made up
    # and must never come out of the parser.
    $script:Win11English = @'

There is 1 interface on the system:

    Name                   : Wi-Fi
    Description            : Intel(R) Wi-Fi 6E AX211 160MHz
    GUID                   : 0f8e6a4e-1111-2222-3333-444455556666
    Physical address       : a4:c3:f0:12:34:56
    Interface type         : Primary
    State                  : connected
    SSID                   : SmithFamilyNet
    AP BSSID               : 9c:53:22:aa:bb:cc
    Band                   : 5 GHz
    Channel                : 44
    Connected Akm-cipher   : [ akm = 00-0f-ac:02, cipher = 00-0f-ac:04 ]
    Link Mode Configured   : 0
    Network type           : Infrastructure
    Radio type             : 802.11ax
    Authentication         : WPA2-Personal
    Cipher                 : CCMP
    Connection mode        : Auto Connect
    Receive rate (Mbps)    : 1201
    Transmit rate (Mbps)   : 864.5
    Signal                 : 93%
    Rssi                   : -43
    Profile                : SmithFamilyNet
    QoS MSCS Configured         : 0
    QoS Map Configured          : 0
    QoS Map Allowed by Policy   : 0

    Hosted network status  : Not available

'@

    # Windows 10, English: "BSSID", no Band and no Rssi lines.
    $script:Win10English = @'

There is 1 interface on the system:

    Name                   : Wi-Fi
    Description            : Realtek RTL8821CE 802.11ac PCIe Adapter
    GUID                   : 11111111-2222-3333-4444-555555555555
    Physical address       : 00:e0:4c:68:00:01
    State                  : connected
    SSID                   : Shop Guest
    BSSID                  : 00:11:22:33:44:55
    Network type           : Infrastructure
    Radio type             : 802.11n
    Authentication         : WPA2-Personal
    Cipher                 : CCMP
    Connection mode        : Profile
    Channel                : 6
    Receive rate (Mbps)    : 72.2
    Transmit rate (Mbps)   : 72.2
    Signal                 : 31%
    Profile                : Shop Guest

    Hosted network status  : Not available

'@

    # Windows 10, German: none of the English keys.
    $script:German = @'

Es ist 1 Schnittstelle auf dem System vorhanden:

    Name                   : WLAN
    Beschreibung           : Intel(R) Wi-Fi 6 AX201 160MHz
    GUID                   : 22222222-3333-4444-5555-666666666666
    Physische Adresse      : 3c:f0:11:22:33:44
    Status                 : Verbunden
    SSID                   : Heimnetz
    BSSID                  : 66:77:88:99:aa:bb
    Netzwerktyp            : Infrastruktur
    Funktyp                : 802.11ac
    Authentifizierung      : WPA2-Personal
    Verschluesselung       : CCMP
    Verbindungsmodus       : Automatische Verbindung
    Kanal                  : 36
    Empfangsrate (MBit/s)  : 866.7
    Uebertragungsrate (MBit/s) : 866.7
    Signal                 : 78 %
    Profil                 : Heimnetz

'@

    $script:LocationOff = @'
Network shell commands need location permission to access WLAN information. Turn on Location services on the Location page in Privacy & security settings.
'@

    function Get-OnlyBlock([string]$Text) {
        $blocks = ConvertFrom-PCDoctorWlanInterfaces -Text $Text
        return (Select-PCDoctorWlanInterface -Interfaces $blocks -Description '')
    }
}

Describe 'Get-PCDoctorNetworkStats' {
    It 'counts sent, lost, percentiles, jitter and loss bursts' {
        $samples = @(10, 12, $null, $null, 11, 30, $null, 10, 10, 10)
        $s = Get-PCDoctorNetworkStats -Samples $samples
        $s.sent | Should -Be 10
        $s.received | Should -Be 7
        $s.lost | Should -Be 3
        $s.loss_pct | Should -Be 30
        $s.min_ms | Should -Be 10
        $s.median_ms | Should -Be 10
        $s.max_ms | Should -Be 30
        $s.p95_ms | Should -Be 30
        # |12-10| + |11-12| + |30-11| + |10-30| + 0 + 0 = 42 over 6 steps
        $s.jitter_ms | Should -Be 7
        $s.loss_bursts | Should -Be 2
        $s.longest_loss_burst | Should -Be 2
        @($s.lost_at_seconds) | Should -Be @(2, 3, 6)
    }

    It 'takes the middle of two for an even count, nearest rank for the 95th percentile' {
        $s = Get-PCDoctorNetworkStats -Samples @(1..20 | ForEach-Object { [double]$_ })
        $s.median_ms | Should -Be 10.5
        $s.p95_ms | Should -Be 19
        $s.loss_pct | Should -Be 0
        $s.loss_bursts | Should -Be 0
    }

    It 'handles all lost and no samples' {
        $all = Get-PCDoctorNetworkStats -Samples @($null, $null, $null)
        $all.lost | Should -Be 3
        $all.loss_pct | Should -Be 100
        $all.median_ms | Should -BeNullOrEmpty
        $all.jitter_ms | Should -BeNullOrEmpty
        $all.longest_loss_burst | Should -Be 3
        $none = Get-PCDoctorNetworkStats -Samples $null
        $none.sent | Should -Be 0
        $none.loss_pct | Should -BeNullOrEmpty
    }

    It 'keeps at most 100 loss times' {
        $s = Get-PCDoctorNetworkStats -Samples (New-Object object[] 250)
        $s.lost | Should -Be 250
        @($s.lost_at_seconds).Count | Should -Be 100
    }
}

Describe 'ConvertFrom-PCDoctorWlanInterfaces' {
    It 'reads Windows 11 English output' {
        $b = Get-OnlyBlock $script:Win11English
        $b.language | Should -Be 'english'
        $b.description | Should -Be 'Intel(R) Wi-Fi 6E AX211 160MHz'
        $b.state | Should -Be 'connected'
        $b.band | Should -Be '5 GHz'
        $b.channel | Should -Be 44
        $b.radio_type | Should -Be '802.11ax'
        $b.receive_rate_mbps | Should -Be 1201
        $b.transmit_rate_mbps | Should -Be 864.5
        $b.signal_pct | Should -Be 93
        $b.rssi_dbm | Should -Be -43
    }

    It 'reads Windows 10 English output without Band or Rssi' {
        $b = Get-OnlyBlock $script:Win10English
        $b.signal_pct | Should -Be 31
        $b.channel | Should -Be 6
        $b.Contains('band') | Should -BeFalse
        $b.Contains('rssi_dbm') | Should -BeFalse
        $wifi = ConvertTo-PCDoctorWifiRecord -Samples @($b)
        $wifi.band | Should -Be '2.4 GHz'
        $wifi.band_from | Should -Be 'channel'
        $wifi.rssi_dbm | Should -BeNullOrEmpty
    }

    It 'reads only the signal from another language and says so' {
        $b = Get-OnlyBlock $script:German
        $b.language | Should -Be 'other'
        $b.signal_pct | Should -Be 78
        $wifi = ConvertTo-PCDoctorWifiRecord -Samples @($b)
        $wifi.read | Should -BeTrue
        $wifi.language | Should -Be 'other'
        $wifi.signal_pct | Should -Be 78
        $wifi.channel | Should -BeNullOrEmpty
        $wifi.band | Should -BeNullOrEmpty
        $wifi.roams | Should -Be 0
    }

    It 'never lets the SSID, BSSID, MAC, GUID or profile through' -ForEach @(
        @{ text = 'Win11English' }, @{ text = 'Win10English' }, @{ text = 'German' }
    ) {
        $sample = switch ($text) { 'Win11English' { $script:Win11English } 'Win10English' { $script:Win10English } default { $script:German } }
        $blocks = ConvertFrom-PCDoctorWlanInterfaces -Text $sample
        $wifi = ConvertTo-PCDoctorWifiRecord -Samples @(Select-PCDoctorWlanInterface -Interfaces $blocks -Description '')
        $json = ConvertTo-Json -InputObject $wifi -Depth 5
        foreach ($secret in @('SmithFamilyNet', '9c:53:22', 'a4:c3:f0', 'Shop Guest', '00:11:22', '00:e0:4c', 'Heimnetz', '66:77:88', '3c:f0:11', '0f8e6a4e', '11111111', '22222222')) {
            $json | Should -Not -Match ([regex]::Escape($secret))
        }
        $json | Should -Not -Match 'access_point_key'
    }

    It 'gives nothing for messages, and says why' {
        (ConvertFrom-PCDoctorWlanInterfaces -Text $script:LocationOff).Count | Should -Be 0
        (ConvertFrom-PCDoctorWlanInterfaces -Text '').Count | Should -Be 0
        Get-PCDoctorWlanReadProblem -Text $script:LocationOff | Should -Be 'location_off'
        Get-PCDoctorWlanReadProblem -Text 'The Wireless AutoConfig Service (wlansvc) is not running.' | Should -Be 'service_off'
        Get-PCDoctorWlanReadProblem -Text 'There is no wireless interface on the system.' | Should -Be 'no_interface'
        $wifi = ConvertTo-PCDoctorWifiRecord -Samples @($null, $null) -Problem 'location_off'
        $wifi.read | Should -BeFalse
        $wifi.not_read_reason | Should -Be 'location_off'
    }

    It 'picks the adapter under test among two interfaces' {
        $two = $script:Win11English + ($script:Win10English -replace 'There is 1 interface on the system:', '')
        $blocks = ConvertFrom-PCDoctorWlanInterfaces -Text $two
        $chosen = Select-PCDoctorWlanInterface -Interfaces $blocks -Description 'Realtek RTL8821CE 802.11ac PCIe Adapter'
        $chosen.signal_pct | Should -Be 31
    }
}

Describe 'ConvertTo-PCDoctorWifiRecord' {
    It 'summarises signal over samples and counts roams without keeping the access points' {
        $a = [ordered]@{ language = 'english'; state = 'connected'; signal_pct = 60; rssi_dbm = -60; access_point_key = 'aa'; channel = 36; band = '5 GHz' }
        $b = [ordered]@{ language = 'english'; state = 'connected'; signal_pct = 30; rssi_dbm = -75; access_point_key = 'bb'; channel = 36; band = '5 GHz' }
        $c = [ordered]@{ language = 'english'; state = 'disconnected'; access_point_key = $null }
        $wifi = ConvertTo-PCDoctorWifiRecord -Samples @($a, $b, $null, $c, $a)
        $wifi.samples | Should -Be 4
        $wifi.samples_not_connected | Should -Be 1
        $wifi.signal_pct_min | Should -Be 30
        $wifi.signal_pct_avg | Should -Be 50
        $wifi.rssi_dbm_min | Should -Be -75
        $wifi.roams | Should -Be 2
        $wifi.Contains('access_point_key') | Should -BeFalse
    }

    It 'derives the band from the channel' {
        Get-PCDoctorWifiBand -Channel 1 | Should -Be '2.4 GHz'
        Get-PCDoctorWifiBand -Channel 149 | Should -Be '5 GHz'
        Get-PCDoctorWifiBand -Channel 200 | Should -BeNullOrEmpty
        Get-PCDoctorWifiBand -Channel $null | Should -BeNullOrEmpty
    }
}

Describe 'DNS query and reply' {
    It 'builds a standard query for an A record' {
        $q = New-PCDoctorDnsQuery -Name 'www.msftconnecttest.com' -Id 0x1234
        $q[0] | Should -Be 0x12
        $q[1] | Should -Be 0x34
        $q[2] | Should -Be 0x01
        $q[5] | Should -Be 1
        $q[12] | Should -Be 3
        [System.Text.Encoding]::ASCII.GetString($q, 13, 3) | Should -Be 'www'
        $q.Length | Should -Be (12 + 25 + 4)
        $q[$q.Length - 3] | Should -Be 1
    }

    It 'reads only a reply with the same id' {
        $reply = [byte[]](0x12, 0x34, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0)
        $r = Read-PCDoctorDnsReply -Bytes $reply -Id 0x1234
        $r.reply | Should -BeTrue
        $r.rcode | Should -Be 0
        $r.answers | Should -Be 2
        (Read-PCDoctorDnsReply -Bytes $reply -Id 0x1235).reply | Should -BeFalse
        (Read-PCDoctorDnsReply -Bytes ([byte[]](0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0)) -Id 0x1234).reply | Should -BeFalse
        (Read-PCDoctorDnsReply -Bytes ([byte[]](1, 2, 3)) -Id 0x0102).reply | Should -BeFalse
        (Read-PCDoctorDnsReply -Bytes ([byte[]](0x12, 0x34, 0x81, 0x83, 0, 1, 0, 0, 0, 0, 0, 0)) -Id 0x1234).rcode | Should -Be 3
    }

    It 'summarises lookup times' {
        $d = Get-PCDoctorNetworkDnsStats -Times @(20.04, $null, 10, 30) -ServerKind 'router'
        $d.lookups | Should -Be 4
        $d.failed | Should -Be 1
        $d.median_ms | Should -Be 20
        $d.min_ms | Should -Be 10
        $d.server | Should -Be 'router'
        $d.name | Should -Be 'www.msftconnecttest.com'
        @($d.times_ms).Count | Should -Be 4
    }

    It 'records no server kind as null, not an empty string' {
        $d = Get-PCDoctorNetworkDnsStats -Times @() -ServerKind $null
        ($null -eq $d.server) | Should -BeTrue
        $d.lookups | Should -Be 0
    }

    It 'gives no time for a server that does not answer' {
        Measure-PCDoctorDnsLookup -Server $null | Should -BeNullOrEmpty
        # TEST-NET-1 is never routed: no answer within the timeout.
        Measure-PCDoctorDnsLookup -Server ([System.Net.IPAddress]::Parse('192.0.2.1')) -TimeoutMs 300 | Should -BeNullOrEmpty
    }
}

Describe 'Adapter facts' {
    It 'tells Wi-Fi from Ethernet' {
        Get-PCDoctorNetworkAdapterKind -InterfaceType 'Wireless80211' -PhysicalMedia '' | Should -Be 'wifi'
        Get-PCDoctorNetworkAdapterKind -InterfaceType 'Ethernet' -PhysicalMedia 'Native 802.11' | Should -Be 'wifi'
        Get-PCDoctorNetworkAdapterKind -InterfaceType 'Ethernet' -PhysicalMedia '802.3' | Should -Be 'ethernet'
        Get-PCDoctorNetworkAdapterKind -InterfaceType 'GigabitEthernet' -PhysicalMedia $null | Should -Be 'ethernet'
        Get-PCDoctorNetworkAdapterKind -InterfaceType 'Ppp' -PhysicalMedia '' | Should -Be 'other'
    }

    It 'reads driver dates in every form, in any culture' {
        $old = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
            ConvertTo-PCDoctorNetworkDate -Value '2023-05-17' | Should -Be '2023-05-17'
            ConvertTo-PCDoctorNetworkDate -Value '5/17/2023' | Should -Be '2023-05-17'
            ConvertTo-PCDoctorNetworkDate -Value (Get-Date -Year 2021 -Month 2 -Day 3) | Should -Be '2021-02-03'
            ConvertTo-PCDoctorNetworkDate -Value ([long](New-Object DateTime 2020, 1, 2, 0, 0, 0, ([DateTimeKind]::Utc)).ToFileTimeUtc()) | Should -Be '2020-01-02'
            ConvertTo-PCDoctorNetworkDate -Value 'soon' | Should -BeNullOrEmpty
            ConvertTo-PCDoctorNetworkDate -Value $null | Should -BeNullOrEmpty
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $old
        }
    }

    It 'returns empty facts without a route' {
        $facts = Get-PCDoctorNetworkAdapterFacts -Route $null
        $facts.kind | Should -BeNullOrEmpty
        $facts.Contains('driver_date') | Should -BeTrue
    }
}

Describe 'ConvertTo-PCDoctorNetworkTestRecord' {
    It 'lists the router first and keeps Wi-Fi only for a Wi-Fi adapter' {
        $public = @{ '1.1.1.1' = @(15, 16, $null); '8.8.8.8' = @(20, 21, 22) }
        $adapter = [ordered]@{ kind = 'wifi'; description = 'x' }
        $wifi = [ordered]@{ read = $true; signal_pct = 50 }
        $r = ConvertTo-PCDoctorNetworkTestRecord -RequestedSeconds 3 -Seconds 3.04 -StoppedEarly $false -GatewayFound $true `
            -GatewaySamples @(1, 2, 3) -PublicSamples $public -Dns $null -Adapter $adapter -Wifi $wifi
        @($r.targets).Count | Should -Be 3
        $r.targets[0].name | Should -Be 'router'
        $r.targets[0].kind | Should -Be 'gateway'
        $r.targets[1].name | Should -Be '1.1.1.1'
        $r.targets[1].lost | Should -Be 1
        $r.seconds | Should -Be 3
        $r.wifi.signal_pct | Should -Be 50
        $adapter.kind = 'ethernet'
        $r2 = ConvertTo-PCDoctorNetworkTestRecord -RequestedSeconds 3 -Seconds 3 -StoppedEarly $true -GatewayFound $false `
            -GatewaySamples $null -PublicSamples $public -Dns $null -Adapter $adapter -Wifi $wifi
        @($r2.targets).Count | Should -Be 2
        $r2.wifi | Should -BeNullOrEmpty
        $r2.gateway_found | Should -BeFalse
        $lines = Format-PCDoctorNetworkTestVerdict -Record $r2
        ($lines -join "`n") | Should -Match 'No router'
    }

    It 'formats the progress line with invariant numbers' {
        $old = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $line = Format-PCDoctorNetworkProgress -Elapsed 5 -Total 120 -Names @('router', '1.1.1.1') -Last @(2.5, $null) -Lost @(0, 3)
            $line | Should -Match 'router 2\.5 ms \(0 lost\)'
            $line | Should -Match '1\.1\.1\.1 lost \(3 lost\)'
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $old
        }
    }
}

Describe 'Test-PCDoctorNetwork.ps1' {
    It 'writes a network_test run in 5 seconds, router or not' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
        $out = Join-Path $TestDrive 'runs'
        $shell = (Get-Process -Id $PID).Path
        $script = Join-Path $PSScriptRoot '..\Test-PCDoctorNetwork.ps1'
        & $shell -NoProfile -ExecutionPolicy Bypass -File $script -Seconds 5 -NoSpecs -NonInteractive -OutputDir $out | Out-Host
        $LASTEXITCODE | Should -Be 0
        $folder = Get-ChildItem -LiteralPath $out -Directory | Select-Object -First 1
        $folder.Name | Should -Match '^PCDoctor-nettest-\d{8}-\d{6}$'
        Test-Path -LiteralPath (Join-Path $out ($folder.Name + '.zip')) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $out 'network-test-progress.txt') | Should -BeFalse
        $text = Get-Content -LiteralPath (Join-Path $folder.FullName 'manifest.json') -Raw
        $manifest = $text | ConvertFrom-Json
        $manifest.mode | Should -Be 'network_test'
        $manifest.label | Should -Be 'Network test (5 s)'
        $test = $manifest.network_test
        $test.requested_seconds | Should -Be 5
        $public = @($test.targets | Where-Object { $_.kind -eq 'internet' })
        $public.Count | Should -Be 2
        foreach ($t in $public) { $t.sent | Should -Be 5 }
        if ($test.gateway_found) { @($test.targets)[0].name | Should -Be 'router' }
        $test.dns.name | Should -Be 'www.msftconnecttest.com'
        # No address of this PC in the result.
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            foreach ($address in $nic.GetIPProperties().UnicastAddresses) {
                $ip = $address.Address.ToString()
                if ($ip -ne '127.0.0.1' -and $ip -ne '::1') { $text | Should -Not -Match ([regex]::Escape('"' + $ip)) }
            }
            $mac = $nic.GetPhysicalAddress().ToString()
            if ($mac.Length -ge 12 -and $mac -notmatch '^0+$') { $text | Should -Not -Match $mac }
        }
    }
}
