# PC Doctor network test - functions.
#
# Used by Test-PCDoctorNetwork.ps1. For "my internet is slow" and "the Wi-Fi
# drops" jobs: it pings the router (the default gateway) and two public DNS
# servers by IP address (1.1.1.1 and 8.8.8.8) once a second each, times a few
# DNS lookups of one fixed name through the PC's own DNS server, and reads the
# active adapter's facts and, for Wi-Fi, the signal from netsh.
#
# It contacts nothing else and changes nothing on the PC. It never records
# the network's name (SSID), the access point's address (BSSID), the
# adapter's MAC address or any IP address of the PC or the router: only the
# measurements (docs/privacy.md).
#
# Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file plain
# ASCII. Traps on 5.1: [math]::Max(0, $int64) picks the Int32 overload, and
# @() over a List of dictionaries throws (use .ToArray()).

$ErrorActionPreference = 'Continue'

$script:NetInvariant = [System.Globalization.CultureInfo]::InvariantCulture
# The public hosts, by IP address so no DNS lookup is needed to reach them:
# Cloudflare's and Google's public DNS servers, which answer pings and are
# close to almost every ISP's network.
$script:NetPublicHosts = @('1.1.1.1', '8.8.8.8')
# The name the DNS lookups ask for: Windows' own internet check
# (NCSI) asks for it too, so the lookups add no new party.
$script:NetDnsName = 'www.msftconnecttest.com'
$script:NetDnsLookups = 5
$script:NetDnsTimeoutMs = 2000
# A reply slower than this counts as lost. 1.5 s is far beyond any working
# connection (satellite is about 0.6 s), so only real drops count.
$script:NetPingTimeoutMs = 1500
# How many loss times (seconds into the test) are kept per target.
$script:NetLostAtKept = 100
# How often netsh is asked for the Wi-Fi signal, in seconds.
$script:NetWifiEverySeconds = 10

# English netsh keys -> record fields. Everything else in netsh's output
# (Name, GUID, Physical address, SSID, Profile, ...) is never kept.
$script:WlanKeys = @{
    'description'         = 'description'
    'state'               = 'state'
    'band'                = 'band'
    'channel'             = 'channel'
    'radio type'          = 'radio_type'
    'receive rate (mbps)' = 'receive_rate_mbps'
    'transmit rate (mbps)' = 'transmit_rate_mbps'
    'signal'              = 'signal_pct'
    'rssi'                = 'rssi_dbm'
    # Only to count changes of access point (roaming). Held in memory while
    # the test runs, never written: see ConvertTo-PCDoctorWifiRecord.
    'bssid'               = 'access_point_key'
    'ap bssid'            = 'access_point_key'
}

function Get-PCDoctorNetworkPublicHosts { return , @($script:NetPublicHosts) }
function Get-PCDoctorNetworkDnsName { return $script:NetDnsName }
function Get-PCDoctorNetworkPingTimeout { return $script:NetPingTimeoutMs }
function Get-PCDoctorNetworkWifiInterval { return $script:NetWifiEverySeconds }

function Get-PCDoctorNetworkPercentile {
    # Nearest-rank percentile of numbers already sorted (ascending).
    param([double[]]$Sorted, [double]$Percent)
    if ($null -eq $Sorted -or $Sorted.Count -eq 0) { return $null }
    $rank = [int][math]::Ceiling($Percent / 100.0 * $Sorted.Count)
    if ($rank -lt 1) { $rank = 1 }
    if ($rank -gt $Sorted.Count) { $rank = $Sorted.Count }
    return $Sorted[$rank - 1]
}

function Get-PCDoctorNetworkStats {
    # Ping statistics from one sample per second: a number (round trip in
    # ms) or $null (lost). Jitter is the average change between consecutive
    # replies (RFC 3550's idea without its smoothing); a loss burst is a run
    # of one or more lost pings in a row.
    param([object[]]$Samples)
    if ($null -eq $Samples) { $Samples = @() }
    $times = New-Object System.Collections.Generic.List[double]
    $lostAt = New-Object System.Collections.Generic.List[int]
    $bursts = 0
    $longest = 0
    $run = 0
    $jitterSum = 0.0
    $jitterCount = 0
    $previous = $null
    $index = 0
    foreach ($sample in $Samples) {
        if ($null -eq $sample) {
            if ($lostAt.Count -lt $script:NetLostAtKept) { $lostAt.Add($index) }
            if ($run -eq 0) { $bursts++ }
            $run++
            if ($run -gt $longest) { $longest = $run }
        } else {
            $ms = [double]$sample
            $times.Add($ms)
            if ($null -ne $previous) {
                $jitterSum += [math]::Abs($ms - [double]$previous)
                $jitterCount++
            }
            $previous = $ms
            $run = 0
        }
        $index++
    }
    $sent = $index
    $received = $times.Count
    $lost = $sent - $received
    $sorted = $times.ToArray()
    [array]::Sort($sorted)
    $median = $null
    $avg = $null
    if ($received -gt 0) {
        $middle = [int][math]::Floor($received / 2)
        if ($received % 2 -eq 1) { $median = $sorted[$middle] }
        else { $median = ($sorted[$middle - 1] + $sorted[$middle]) / 2.0 }
        $sum = 0.0
        foreach ($t in $sorted) { $sum += $t }
        $avg = $sum / $received
    }
    $round = { param($v) if ($null -eq $v) { $null } else { [math]::Round([double]$v, 1) } }
    return [ordered]@{
        sent               = [int]$sent
        received           = [int]$received
        lost               = [int]$lost
        loss_pct           = $(if ($sent -gt 0) { [math]::Round($lost * 100.0 / $sent, 1) } else { $null })
        min_ms             = (& $round $(if ($received -gt 0) { $sorted[0] } else { $null }))
        median_ms          = (& $round $median)
        avg_ms             = (& $round $avg)
        p95_ms             = (& $round (Get-PCDoctorNetworkPercentile -Sorted $sorted -Percent 95))
        max_ms             = (& $round $(if ($received -gt 0) { $sorted[$received - 1] } else { $null }))
        jitter_ms          = $(if ($jitterCount -gt 0) { [math]::Round($jitterSum / $jitterCount, 1) } else { $null })
        loss_bursts        = [int]$bursts
        longest_loss_burst = [int]$longest
        lost_at_seconds    = $lostAt.ToArray()
    }
}

# ---------------------------------------------------------------- Wi-Fi

function Get-PCDoctorWifiBand {
    # The band from the channel number, for older Windows whose netsh has no
    # "Band" line (Windows 10 has no 6 GHz, so 1-14 is always 2.4 GHz there).
    param($Channel)
    if ($null -eq $Channel) { return $null }
    $c = [int]$Channel
    if ($c -ge 1 -and $c -le 14) { return '2.4 GHz' }
    if ($c -ge 32 -and $c -le 177) { return '5 GHz' }
    return $null
}

function ConvertFrom-PCDoctorWlanNumber {
    # "93%", "-43", "866.7" -> a number (invariant culture), or $null.
    param([string]$Text, [switch]$Integer)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = ($Text -replace '%', '').Trim()
    $value = 0.0
    if (-not [double]::TryParse($clean, [System.Globalization.NumberStyles]::Float, $script:NetInvariant, [ref]$value)) { return $null }
    if ([double]::IsNaN($value) -or [double]::IsInfinity($value)) { return $null }
    if ($Integer) { return [int][math]::Round($value) }
    return [math]::Round($value, 1)
}

function Complete-PCDoctorWlanBlock {
    # Marks one parsed netsh block English or not, reads the signal of a
    # block in another language from its one percent value, and adds it.
    param($Block, $PercentValues, $Blocks)
    if ($null -eq $Block -or $Block.Count -eq 0) { return }
    # "Signal", "Description" and "BSSID" are the same words in some other
    # languages, so only these mark English output.
    $english = $Block.Contains('state') -or $Block.Contains('channel') -or $Block.Contains('radio_type')
    if ($english) {
        $Block['language'] = 'english'
    } else {
        $Block['language'] = 'other'
        if ($null -eq $Block['signal_pct'] -and $null -ne $PercentValues -and $PercentValues.Count -eq 1) {
            $Block['signal_pct'] = ConvertFrom-PCDoctorWlanNumber -Text $PercentValues[0] -Integer
        }
    }
    $Blocks.Add($Block)
}

function ConvertFrom-PCDoctorWlanInterfaces {
    # Parses `netsh wlan show interfaces`. Returns one ordered dictionary per
    # interface block with only the fields in $script:WlanKeys. netsh is
    # translated into the language of Windows, so the keys are read in
    # English only; a block without the English State, Channel or Radio type
    # lines is marked language = 'other'. Then only its signal is read (by
    # the key when it is also "Signal" in that language, else from the one
    # value that looks like "93%" or "93 %": no other line of this command
    # has a percent value), and BSSID changes are still counted (the key is
    # "BSSID" in every language). Everything else is then "not read".
    param([string]$Text)
    $blocks = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrEmpty($Text)) { return , $blocks.ToArray() }
    $current = $null
    $percentValues = $null
    foreach ($line in ($Text -split "\r?\n")) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            Complete-PCDoctorWlanBlock -Block $current -PercentValues $percentValues -Blocks $blocks
            $current = $null
            continue
        }
        if ($line -notmatch '^\s+(?<key>[^:]+?)\s*:\s?(?<value>.*)$') { continue }
        $key = $Matches['key'].Trim().ToLowerInvariant()
        $value = $Matches['value'].Trim()
        if ($key -eq 'name' -and $null -ne $current -and $current.Count -gt 0) {
            Complete-PCDoctorWlanBlock -Block $current -PercentValues $percentValues -Blocks $blocks
            $current = $null
        }
        if ($null -eq $current) {
            $current = [ordered]@{}
            $percentValues = New-Object System.Collections.Generic.List[string]
            # A block counts once it has a line; its keys may all be unknown.
            $current['_lines'] = 0
        }
        $current['_lines'] = [int]$current['_lines'] + 1
        if ($value -match '^\d{1,3}\s?%$') { $percentValues.Add($value) }
        if (-not $script:WlanKeys.ContainsKey($key)) { continue }
        $field = $script:WlanKeys[$key]
        switch ($field) {
            'signal_pct' { $current[$field] = ConvertFrom-PCDoctorWlanNumber -Text $value -Integer }
            'rssi_dbm' { $current[$field] = ConvertFrom-PCDoctorWlanNumber -Text $value -Integer }
            'channel' { $current[$field] = ConvertFrom-PCDoctorWlanNumber -Text $value -Integer }
            'receive_rate_mbps' { $current[$field] = ConvertFrom-PCDoctorWlanNumber -Text $value }
            'transmit_rate_mbps' { $current[$field] = ConvertFrom-PCDoctorWlanNumber -Text $value }
            'band' {
                if ($value -match '^(2\.4|5|6)\s*GHz') { $current[$field] = $Matches[1] + ' GHz' } else { $current[$field] = $null }
            }
            'description' { $current[$field] = Protect-PCDoctorNetworkText -Text $value }
            'state' { $current[$field] = $value.ToLowerInvariant() }
            'radio_type' { $current[$field] = Protect-PCDoctorNetworkText -Text $value -MaxLength 20 }
            'access_point_key' { $current[$field] = $value.ToLowerInvariant() }
        }
    }
    Complete-PCDoctorWlanBlock -Block $current -PercentValues $percentValues -Blocks $blocks
    foreach ($block in $blocks) { $block.Remove('_lines') }
    return , $blocks.ToArray()
}

function Protect-PCDoctorNetworkText {
    # An adapter's model name or a radio type, made safe to store: printable,
    # short, and scrubbed like event text when the collector module is loaded.
    param([string]$Text, [int]$MaxLength = 120)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text -replace '[\p{Cc}\u200E\u200F\u202A-\u202E\u2066-\u2069]', ' '
    $clean = ($clean -replace ' {2,}', ' ').Trim()
    if (Get-Command -Name Protect-PCDoctorText -ErrorAction SilentlyContinue) {
        $clean = Protect-PCDoctorText -Text $clean -MaxLength $MaxLength
    }
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength) }
    if (-not $clean) { return $null }
    return $clean
}

function Select-PCDoctorWlanInterface {
    # The parsed block of the adapter under test: the one whose description
    # matches, else the only connected one, else the only one with a signal.
    param([object[]]$Interfaces, [string]$Description)
    $all = @($Interfaces | Where-Object { $null -ne $_ })
    if ($all.Count -eq 0) { return $null }
    if ($Description) {
        foreach ($block in $all) {
            if ($block.Contains('description') -and [string]$block['description'] -eq $Description) { return $block }
        }
    }
    $connected = @($all | Where-Object { $_.Contains('state') -and $_['state'] -eq 'connected' })
    if ($connected.Count -eq 1) { return $connected[0] }
    $withSignal = @($all | Where-Object { $_.Contains('signal_pct') -and $null -ne $_['signal_pct'] })
    if ($withSignal.Count -eq 1) { return $withSignal[0] }
    return $null
}

function Get-PCDoctorWlanReadProblem {
    # Why netsh gave no interface, in a word, from its English messages:
    # 'location_off' (Windows 11 24H2 and later only give Wi-Fi details to
    # programs allowed to use the location), 'service_off' (WLAN AutoConfig
    # not running), 'no_interface', or 'not_read'.
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return 'not_read' }
    if ($Text -match '(?i)location') { return 'location_off' }
    if ($Text -match '(?i)wlansvc|AutoConfig Service') { return 'service_off' }
    if ($Text -match '(?i)There is no wireless interface') { return 'no_interface' }
    return 'not_read'
}

function Get-PCDoctorWlanText {
    # `netsh wlan show interfaces`, run from System32 by full path. Returns
    # the text, or '' when it could not run.
    $netsh = Join-Path ([Environment]::SystemDirectory) 'netsh.exe'
    if (-not (Test-Path -LiteralPath $netsh -PathType Leaf)) { return '' }
    try {
        $lines = & $netsh wlan show interfaces 2>&1
        return (@($lines | ForEach-Object { [string]$_ }) -join "`n")
    } catch { return '' }
}

function ConvertTo-PCDoctorWifiRecord {
    # The record's "wifi" field from the netsh samples taken during the test
    # (each a parsed block, or $null when the read failed). The access point
    # key is only compared between samples to count roams; it is not
    # written. $Problem says why nothing was read.
    param([object[]]$Samples, [string]$Problem = '')
    $read = @($Samples | Where-Object { $null -ne $_ })
    if ($read.Count -eq 0) {
        $reason = $(if ($Problem) { $Problem } else { 'not_read' })
        return [ordered]@{ read = $false; not_read_reason = $reason; samples = 0 }
    }
    $signals = New-Object System.Collections.Generic.List[int]
    $rssis = New-Object System.Collections.Generic.List[int]
    $disconnected = 0
    $roams = 0
    $lastKey = $null
    foreach ($sample in $read) {
        if ($sample.Contains('signal_pct') -and $null -ne $sample['signal_pct']) { $signals.Add([int]$sample['signal_pct']) }
        if ($sample.Contains('rssi_dbm') -and $null -ne $sample['rssi_dbm']) { $rssis.Add([int]$sample['rssi_dbm']) }
        if ($sample.Contains('state') -and $sample['state'] -and $sample['state'] -ne 'connected') { $disconnected++ }
        if ($sample.Contains('access_point_key') -and $sample['access_point_key']) {
            if ($null -ne $lastKey -and $lastKey -ne $sample['access_point_key']) { $roams++ }
            $lastKey = $sample['access_point_key']
        }
    }
    $last = $read[$read.Count - 1]
    $get = { param($name) if ($last.Contains($name)) { $last[$name] } else { $null } }
    $channel = & $get 'channel'
    $band = & $get 'band'
    $bandFrom = $null
    if ($band) { $bandFrom = 'netsh' }
    elseif ($null -ne $channel) {
        $band = Get-PCDoctorWifiBand -Channel $channel
        if ($band) { $bandFrom = 'channel' }
    }
    $signalAvg = $null
    $signalMin = $null
    if ($signals.Count -gt 0) {
        $sum = 0
        $min = 100000
        foreach ($s in $signals) { $sum += $s; if ($s -lt $min) { $min = $s } }
        $signalAvg = [math]::Round($sum / $signals.Count, 1)
        $signalMin = $min
    }
    $rssiMin = $null
    $rssiAvg = $null
    if ($rssis.Count -gt 0) {
        $sum = 0
        $min = 0
        foreach ($r in $rssis) { $sum += $r; if ($r -lt $min) { $min = $r } }
        $rssiMin = $min
        $rssiAvg = [math]::Round($sum / $rssis.Count, 1)
    }
    return [ordered]@{
        read               = $true
        not_read_reason    = $null
        language           = $last['language']
        samples            = $read.Count
        samples_not_connected = $disconnected
        signal_pct         = & $get 'signal_pct'
        signal_pct_min     = $signalMin
        signal_pct_avg     = $signalAvg
        rssi_dbm           = & $get 'rssi_dbm'
        rssi_dbm_min       = $rssiMin
        rssi_dbm_avg       = $rssiAvg
        band               = $band
        band_from          = $bandFrom
        channel            = $channel
        radio_type         = & $get 'radio_type'
        receive_rate_mbps  = & $get 'receive_rate_mbps'
        transmit_rate_mbps = & $get 'transmit_rate_mbps'
        roams              = $roams
    }
}

# ---------------------------------------------------------------- DNS

function New-PCDoctorDnsQuery {
    # A standard DNS query (recursion desired) for the A record of $Name.
    param([string]$Name, [int]$Id)
    $bytes = New-Object System.Collections.Generic.List[byte]
    $bytes.Add([byte](($Id -shr 8) -band 0xFF)); $bytes.Add([byte]($Id -band 0xFF))
    $bytes.Add(0x01); $bytes.Add(0x00)              # flags: RD
    $bytes.Add(0x00); $bytes.Add(0x01)              # one question
    $bytes.AddRange([byte[]](0, 0, 0, 0, 0, 0))     # no answer, authority or extra records
    foreach ($label in $Name.TrimEnd('.').Split('.')) {
        $ascii = [System.Text.Encoding]::ASCII.GetBytes($label)
        if ($ascii.Length -lt 1 -or $ascii.Length -gt 63) { throw "Bad DNS name '$Name'" }
        $bytes.Add([byte]$ascii.Length)
        foreach ($b in $ascii) { $bytes.Add($b) }
    }
    $bytes.Add(0x00)
    $bytes.Add(0x00); $bytes.Add(0x01)              # type A
    $bytes.Add(0x00); $bytes.Add(0x01)              # class IN
    return , $bytes.ToArray()
}

function Read-PCDoctorDnsReply {
    # Whether $Bytes is the reply to query $Id, and its result code (0 is a
    # good answer, 3 is "no such name"). Nothing else in it is read.
    param([byte[]]$Bytes, [int]$Id)
    if ($null -eq $Bytes -or $Bytes.Length -lt 12) { return [ordered]@{ reply = $false; rcode = $null; answers = 0 } }
    $replyId = ([int]$Bytes[0] -shl 8) -bor [int]$Bytes[1]
    $isReply = (([int]$Bytes[2] -band 0x80) -ne 0)
    if ($replyId -ne $Id -or -not $isReply) { return [ordered]@{ reply = $false; rcode = $null; answers = 0 } }
    return [ordered]@{
        reply   = $true
        rcode   = ([int]$Bytes[3] -band 0x0F)
        answers = (([int]$Bytes[6] -shl 8) -bor [int]$Bytes[7])
    }
}

function Measure-PCDoctorDnsLookup {
    # One DNS lookup straight to the PC's DNS server over UDP (port 53),
    # timed. Straight to the server so Windows' DNS cache does not answer
    # the second and later lookups in 0 ms. Returns ms, or $null when no
    # good answer came within the timeout.
    param([System.Net.IPAddress]$Server, [string]$Name = $script:NetDnsName, [int]$TimeoutMs = $script:NetDnsTimeoutMs)
    if ($null -eq $Server) { return $null }
    $client = $null
    try {
        $id = Get-Random -Minimum 1 -Maximum 65535
        $query = New-PCDoctorDnsQuery -Name $Name -Id $id
        $client = New-Object System.Net.Sockets.UdpClient ($Server.AddressFamily)
        $client.Client.ReceiveTimeout = $TimeoutMs
        $client.Connect($Server, 53)
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        [void]$client.Send($query, $query.Length)
        $remote = New-Object System.Net.IPEndPoint ([System.Net.IPAddress]::Any, 0)
        while ($clock.ElapsedMilliseconds -lt $TimeoutMs) {
            $answer = $client.Receive([ref]$remote)
            $reply = Read-PCDoctorDnsReply -Bytes $answer -Id $id
            if ($reply.reply) {
                $clock.Stop()
                if ($reply.rcode -eq 0) { return [math]::Round($clock.Elapsed.TotalMilliseconds, 1) }
                return $null
            }
        }
        return $null
    } catch {
        return $null
    } finally {
        if ($client) { $client.Close() }
    }
}

function Get-PCDoctorNetworkDnsStats {
    # The record's "dns" field from the lookup times ($null = failed).
    param([object[]]$Times, [string]$ServerKind, [string]$Name = $script:NetDnsName)
    if ($null -eq $Times) { $Times = @() }
    $ok = New-Object System.Collections.Generic.List[double]
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($t in $Times) {
        if ($null -eq $t) { $all.Add($null) } else { $ok.Add([double]$t); $all.Add([math]::Round([double]$t, 1)) }
    }
    $sorted = $ok.ToArray()
    [array]::Sort($sorted)
    $median = $null
    if ($sorted.Count -gt 0) {
        $middle = [int][math]::Floor($sorted.Count / 2)
        if ($sorted.Count % 2 -eq 1) { $median = $sorted[$middle] } else { $median = ($sorted[$middle - 1] + $sorted[$middle]) / 2.0 }
    }
    # $ServerKind is a [string] parameter, so setting it to $null would give
    # '' again: the record says null when there was no DNS server.
    $kind = $(if ($ServerKind) { $ServerKind } else { $null })
    return [ordered]@{
        name      = $Name
        server    = $kind
        lookups   = $all.Count
        failed    = ($all.Count - $ok.Count)
        times_ms  = $all.ToArray()
        min_ms    = $(if ($sorted.Count -gt 0) { [math]::Round($sorted[0], 1) } else { $null })
        median_ms = $(if ($null -ne $median) { [math]::Round($median, 1) } else { $null })
        max_ms    = $(if ($sorted.Count -gt 0) { [math]::Round($sorted[$sorted.Count - 1], 1) } else { $null })
    }
}

# ---------------------------------------------------------------- adapter

function Get-PCDoctorNetworkAdapterKind {
    # 'wifi', 'ethernet' or 'other' from the .NET interface type and, when
    # known, the NDIS physical medium ('Native 802.11' is Wi-Fi even when the
    # driver reports an Ethernet interface type).
    param([string]$InterfaceType, [string]$PhysicalMedia)
    if ($PhysicalMedia -match '802\.11|Wireless') { return 'wifi' }
    if ($InterfaceType -eq 'Wireless80211') { return 'wifi' }
    if ($InterfaceType -match 'Ethernet') { return 'ethernet' }
    if ($PhysicalMedia -match '802\.3') { return 'ethernet' }
    return 'other'
}

function ConvertTo-PCDoctorNetworkDate {
    # A driver date as "yyyy-MM-dd", from Get-NetAdapter's text, a DateTime
    # or a FILETIME number; $null when it cannot be read.
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) {
        if ($Value.Year -lt 1990) { return $null }
        return $Value.ToString('yyyy-MM-dd', $script:NetInvariant)
    }
    if ($Value -is [long] -or $Value -is [uint64]) {
        try { return (ConvertTo-PCDoctorNetworkDate -Value ([datetime]::FromFileTimeUtc([long]$Value))) } catch { return $null }
    }
    $text = ([string]$Value).Trim()
    $parsed = [datetime]::MinValue
    foreach ($format in @('yyyy-MM-dd', 'M/d/yyyy', 'yyyyMMdd')) {
        if ([datetime]::TryParseExact($text, $format, $script:NetInvariant, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            return (ConvertTo-PCDoctorNetworkDate -Value $parsed)
        }
    }
    return $null
}

function Get-PCDoctorNetworkRoute {
    # The adapter the PC uses for the internet: the one whose IPv4 default
    # route has the lowest metric (Get-NetRoute), else the first adapter that
    # is up and has an IPv4 gateway (Wi-Fi and Ethernet before others).
    # Returns $null when no adapter has a gateway. The addresses returned
    # are used for the test only, never recorded.
    $metricByIndex = @{}
    try {
        $interfaceMetric = @{}
        foreach ($ip in @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop)) { $interfaceMetric[[int]$ip.ifIndex] = [int]$ip.InterfaceMetric }
        foreach ($route in @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop)) {
            $index = [int]$route.ifIndex
            $total = [int]$route.RouteMetric
            if ($interfaceMetric.ContainsKey($index)) { $total += $interfaceMetric[$index] }
            if (-not $metricByIndex.ContainsKey($index) -or $total -lt $metricByIndex[$index]) { $metricByIndex[$index] = $total }
        }
    } catch { }
    $candidates = New-Object System.Collections.Generic.List[object]
    $all = @()
    try { $all = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() } catch { }
    foreach ($nic in $all) {
        try {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            $type = [string]$nic.NetworkInterfaceType
            if ($type -eq 'Loopback' -or $type -eq 'Tunnel') { continue }
            $props = $nic.GetIPProperties()
            $gateway = $null
            foreach ($g in $props.GatewayAddresses) {
                $address = $g.Address
                if ($address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and -not $address.Equals([System.Net.IPAddress]::Any)) { $gateway = $address; break }
            }
            if ($null -eq $gateway) { continue }
            $index = $null
            try { $index = [int]$props.GetIPv4Properties().Index } catch { }
            $metric = [int]::MaxValue
            if ($null -ne $index -and $metricByIndex.ContainsKey($index)) { $metric = $metricByIndex[$index] }
            $preference = $(if ($type -eq 'Wireless80211' -or $type -match 'Ethernet') { 0 } else { 1 })
            $dns = New-Object System.Collections.Generic.List[System.Net.IPAddress]
            foreach ($d in $props.DnsAddresses) { if ($d.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) { $dns.Add($d) } }
            foreach ($d in $props.DnsAddresses) {
                if ($d.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6 -and -not $d.IsIPv6SiteLocal) { $dns.Add($d) }
            }
            $candidates.Add([pscustomobject]@{
                    Interface  = $nic
                    Index      = $index
                    Gateway    = $gateway
                    DnsServers = $dns.ToArray()
                    Metric     = $metric
                    Preference = $preference
                })
        } catch { }
    }
    if ($candidates.Count -eq 0) { return $null }
    return ($candidates.ToArray() | Sort-Object -Property Metric, Preference | Select-Object -First 1)
}

function Get-PCDoctorNetworkAdapterFacts {
    # Model, kind, link speed and driver of the adapter under test. The
    # connection name (which a person can rename), MAC and IP addresses are
    # not read into the result.
    param($Route)
    $facts = [ordered]@{
        kind            = $null
        description     = $null
        link_speed_mbps = $null
        driver_version  = $null
        driver_date     = $null
        driver_provider = $null
        virtual         = $null
    }
    if ($null -eq $Route) { return $facts }
    $nic = $Route.Interface
    $media = $null
    $facts.description = Protect-PCDoctorNetworkText -Text ([string]$nic.Description)
    try {
        $speed = [int64]$nic.Speed
        if ($speed -gt 0) { $facts.link_speed_mbps = [math]::Round([double]$speed / 1000000.0, 1) }
    } catch { }
    if ($null -ne $Route.Index) {
        try {
            $adapter = Get-NetAdapter -InterfaceIndex $Route.Index -ErrorAction Stop | Select-Object -First 1
            $media = [string]$adapter.PhysicalMediaType
            $version = [string]$adapter.DriverVersionString
            if (-not $version) { $version = [string]$adapter.DriverVersion }
            if ($version) { $facts.driver_version = Protect-PCDoctorNetworkText -Text $version -MaxLength 40 }
            $facts.driver_date = ConvertTo-PCDoctorNetworkDate -Value $adapter.DriverDate
            if (-not $facts.driver_date -and $null -ne $adapter.DriverDateData) { $facts.driver_date = ConvertTo-PCDoctorNetworkDate -Value ([long]$adapter.DriverDateData) }
            if ($adapter.DriverProvider) { $facts.driver_provider = Protect-PCDoctorNetworkText -Text ([string]$adapter.DriverProvider) -MaxLength 60 }
            if ($null -ne $adapter.Virtual) { $facts.virtual = [bool]$adapter.Virtual }
        } catch { }
    }
    if (-not $facts.driver_version -and $facts.description -and (Get-Command -Name Get-CimInstance -ErrorAction SilentlyContinue)) {
        # Older Windows without the NetAdapter module: the signed-driver list.
        try {
            $name = ([string]$nic.Description) -replace '\\', '\\' -replace "'", "\'"
            $driver = Get-CimInstance -ClassName Win32_PnPSignedDriver -Filter "DeviceClass='NET' AND DeviceName='$name'" -ErrorAction Stop | Select-Object -First 1
            if ($driver) {
                if ($driver.DriverVersion) { $facts.driver_version = Protect-PCDoctorNetworkText -Text ([string]$driver.DriverVersion) -MaxLength 40 }
                $facts.driver_date = ConvertTo-PCDoctorNetworkDate -Value $driver.DriverDate
                if ($driver.DriverProviderName) { $facts.driver_provider = Protect-PCDoctorNetworkText -Text ([string]$driver.DriverProviderName) -MaxLength 60 }
            }
        } catch { }
    }
    $facts.kind = Get-PCDoctorNetworkAdapterKind -InterfaceType ([string]$nic.NetworkInterfaceType) -PhysicalMedia $media
    return $facts
}

# ---------------------------------------------------------------- pings

function New-PCDoctorNetworkPingers {
    # One Ping object per target: each can have one request in flight.
    param([int]$Count)
    $pings = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $Count; $i++) { $pings.Add((New-Object System.Net.NetworkInformation.Ping)) }
    return , $pings.ToArray()
}

function Invoke-PCDoctorNetworkPingRound {
    # One ping to every address at the same time. Returns one entry per
    # address: the round trip in ms, or $null (lost, timed out, no route,
    # or no address).
    param([object[]]$Pings, [object[]]$Addresses, [int]$TimeoutMs = $script:NetPingTimeoutMs)
    $count = $Addresses.Count
    $tasks = New-Object object[] $count
    for ($i = 0; $i -lt $count; $i++) {
        if ($null -eq $Addresses[$i]) { continue }
        try { $tasks[$i] = $Pings[$i].SendPingAsync([System.Net.IPAddress]$Addresses[$i], $TimeoutMs) } catch { $tasks[$i] = $null }
    }
    $pending = New-Object System.Collections.Generic.List[System.Threading.Tasks.Task]
    foreach ($task in $tasks) { if ($null -ne $task) { $pending.Add($task) } }
    if ($pending.Count -gt 0) {
        try { [void][System.Threading.Tasks.Task]::WaitAll($pending.ToArray(), $TimeoutMs + 1000) } catch { }
    }
    $results = New-Object object[] $count
    for ($i = 0; $i -lt $count; $i++) {
        $task = $tasks[$i]
        if ($null -eq $task) { continue }
        try {
            if ([string]$task.Status -eq 'RanToCompletion' -and [string]$task.Result.Status -eq 'Success') {
                $results[$i] = [double]$task.Result.RoundtripTime
            }
        } catch { }
    }
    return , $results
}

# ---------------------------------------------------------------- record

function ConvertTo-PCDoctorNetworkTestRecord {
    # The manifest's "network_test" field (docs/run-format.md).
    param(
        [int]$RequestedSeconds,
        [double]$Seconds,
        [bool]$StoppedEarly,
        [bool]$GatewayFound,
        [object[]]$GatewaySamples,
        [hashtable]$PublicSamples,
        $Dns,
        $Adapter,
        $Wifi
    )
    $targets = New-Object System.Collections.Generic.List[object]
    if ($GatewayFound) {
        $entry = [ordered]@{ name = 'router'; kind = 'gateway' }
        $stats = Get-PCDoctorNetworkStats -Samples $GatewaySamples
        foreach ($key in $stats.Keys) { $entry[$key] = $stats[$key] }
        $targets.Add($entry)
    }
    foreach ($name in $script:NetPublicHosts) {
        if (-not $PublicSamples.ContainsKey($name)) { continue }
        $entry = [ordered]@{ name = $name; kind = 'internet' }
        $stats = Get-PCDoctorNetworkStats -Samples $PublicSamples[$name]
        foreach ($key in $stats.Keys) { $entry[$key] = $stats[$key] }
        $targets.Add($entry)
    }
    $wifiRecord = $null
    if ($Adapter -and $Adapter.kind -eq 'wifi') { $wifiRecord = $Wifi }
    return [ordered]@{
        requested_seconds = $RequestedSeconds
        seconds           = [math]::Round($Seconds, 1)
        stopped_early     = $StoppedEarly
        interval_seconds  = 1
        timeout_ms        = $script:NetPingTimeoutMs
        gateway_found     = $GatewayFound
        targets           = $targets.ToArray()
        dns               = $Dns
        adapter           = $Adapter
        wifi              = $wifiRecord
    }
}

function Format-PCDoctorNetworkMs {
    param($Value)
    if ($null -eq $Value) { return '-' }
    return ([double]$Value).ToString('0.#', $script:NetInvariant) + ' ms'
}

function Format-PCDoctorNetworkProgress {
    # The progress line: seconds done, and per target the last reply and
    # the losses so far. $Last and $Lost are in the same order as $Names.
    param([int]$Elapsed, [int]$Total, [string[]]$Names, [object[]]$Last, [int[]]$Lost)
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add(('{0,4}/{1} s' -f $Elapsed, $Total))
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $ms = $(if ($null -eq $Last[$i]) { 'lost' } else { Format-PCDoctorNetworkMs -Value $Last[$i] })
        $parts.Add(('{0} {1} ({2} lost)' -f $Names[$i], $ms, $Lost[$i]))
    }
    return ($parts.ToArray() -join '  ')
}

function Format-PCDoctorNetworkTestVerdict {
    # What the console says at the end, in plain words. The diagnosis on the
    # dashboard says more. Returns lines.
    param($Record)
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($t in @($Record.targets)) {
        $label = $(if ($t.kind -eq 'gateway') { 'Router' } else { 'Internet (' + $t.name + ')' })
        $loss = $(if ($null -ne $t.loss_pct) { ([double]$t.loss_pct).ToString('0.#', $script:NetInvariant) + '%' } else { '-' })
        $lines.Add(('{0}: {1} of {2} lost ({3}), median {4}, 95% under {5}, jitter {6}' -f $label, $t.lost, $t.sent, $loss,
                (Format-PCDoctorNetworkMs $t.median_ms), (Format-PCDoctorNetworkMs $t.p95_ms), (Format-PCDoctorNetworkMs $t.jitter_ms)))
    }
    if (-not $Record.gateway_found) { $lines.Add('No router (default gateway) was found, so the local network could not be tested on its own.') }
    $routerTarget = @($Record.targets | Where-Object { $_.kind -eq 'gateway' }) | Select-Object -First 1
    $internetAnswered = @($Record.targets | Where-Object { $_.kind -eq 'internet' -and [int]$_.received -gt 0 }).Count -gt 0
    if ($routerTarget -and [int]$routerTarget.sent -gt 0 -and [int]$routerTarget.received -eq 0 -and $internetAnswered) {
        $lines.Add('The router answered no ping while the internet did: some routers ignore pings, so its losses say nothing here.')
    }
    $dns = $Record.dns
    if ($dns -and [int]$dns.lookups -gt 0) {
        $lines.Add(('DNS: {0} of {1} lookups answered, median {2}' -f ([int]$dns.lookups - [int]$dns.failed), $dns.lookups, (Format-PCDoctorNetworkMs $dns.median_ms)))
    }
    $wifi = $Record.wifi
    if ($wifi) {
        if ($wifi.read) {
            $bits = @()
            if ($null -ne $wifi.signal_pct_avg) { $bits += ('signal {0}% on average (lowest {1}%)' -f $wifi.signal_pct_avg, $wifi.signal_pct_min) }
            if ($null -ne $wifi.rssi_dbm) { $bits += ('RSSI {0} dBm' -f $wifi.rssi_dbm) }
            if ($wifi.band) { $bits += [string]$wifi.band }
            if ($null -ne $wifi.channel) { $bits += ('channel {0}' -f $wifi.channel) }
            if ($wifi.radio_type) { $bits += [string]$wifi.radio_type }
            $lines.Add('Wi-Fi: ' + ($bits -join ', ') + '.')
            if ($wifi.language -eq 'other') { $lines.Add('Windows is not in English, so only the Wi-Fi signal could be read (band, channel and radio type were not read).') }
        } elseif ($wifi.not_read_reason -eq 'location_off') {
            $lines.Add('Wi-Fi signal not read: Windows only shows it to programs allowed to use the location. Settings > Privacy & security > Location: turn on Location services and "Let desktop apps access your location", then test again.')
        } else {
            $lines.Add('Wi-Fi signal not read (' + [string]$wifi.not_read_reason + ').')
        }
    }
    $lines.Add('The diagnosis on the dashboard explains what the numbers mean and what to do next.')
    return , $lines.ToArray()
}

function Test-PCDoctorNetworkStopKey {
    # True when Q, Esc or Ctrl+C was pressed in this console. False when
    # there is no console to read.
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::Q -or $key.Key -eq [ConsoleKey]::Escape) { return $true }
            if ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control)) { return $true }
        }
    } catch { }
    return $false
}

Export-ModuleMember -Function *-PCDoctorNetwork*, *-PCDoctorWlan*, *-PCDoctorWifi*, *-PCDoctorDns*
