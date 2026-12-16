# PC Doctor laptop battery report - functions.
#
# Used by Collect-PCDoctor.ps1, and imported only when the PC has a battery
# (laptops). It runs Windows' own battery report,
#   powercfg /batteryreport /output <file> /xml
# from System32, reads the XML it writes, keeps a few numbers and deletes the
# file. Nothing on the PC changes.
#
# Needs PCDoctorCollector.psm1 imported first (Invoke-PCDoctorSystemTool,
# Protect-PCDoctorText, Test-PCDoctorAdmin, New-PCDoctorSecureFolder,
# ConvertTo-PCDoctorIsoTime), as PCDoctorMemoryTest.psm1 does.
#
# What is kept (docs/run-format.md, specs.json battery_report): capacities,
# cycle count, chemistry, the battery's maker and model name, the last 12
# periods of the capacity history, Windows' battery life estimates and how
# many recent usage entries of each kind there were. What is never kept: the
# battery's serial number, the computer name and BIOS fields the report also
# holds, and anything about programs (the battery report has no program
# names; the parts of it that are not listed here are not read).
#
# The XML format is not documented by Microsoft. The names below are those
# the report is known to use (Batteries/Battery with Id, Manufacturer,
# Chemistry, DesignCapacity, FullChargeCapacity, CycleCount; History/
# HistoryEntry; RecentUsage/UsageEntry; RuntimeEstimates and
# BatteryLifeEstimates). Every lookup ignores the namespace and the letter
# case, and accepts a value as an attribute or a child element, so a small
# difference between Windows versions does not lose the field.
#
# Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file plain ASCII.

$ErrorActionPreference = 'Continue'

$script:BatInvariant = [System.Globalization.CultureInfo]::InvariantCulture
# A battery report with a year of daily history is a few hundred KB. Anything
# far bigger is not one: stop before reading it.
$script:BatteryReportMaxBytes = [int64]16MB
$script:BatteryHistoryKept = 12
$script:BatteryMaxBatteries = 4
# Plausible capacities, in mWh: a phone-sized cell to a big laptop pack, with
# room either side. A value outside is a misread and becomes null.
$script:BatteryMinMwh = [int64]500
$script:BatteryMaxMwh = [int64]500000
# A battery life estimate over a month is not a reading.
$script:BatteryMaxRuntimeSeconds = [int64](31 * 24 * 3600)

function Get-PCDoctorBatteryChild {
    # The value of an attribute or child element of $Element, by name, ignoring
    # namespace and case. The first name that has a non-empty value wins.
    param($Element, [string[]]$Names)
    if ($null -eq $Element) { return $null }
    foreach ($name in $Names) {
        foreach ($attribute in @($Element.get_Attributes())) {
            if ($null -eq $attribute) { continue }
            if ([string]::Equals($attribute.get_LocalName(), $name, [StringComparison]::OrdinalIgnoreCase)) {
                $value = ([string]$attribute.get_Value()).Trim()
                if ($value.Length -gt 0) { return $value }
            }
        }
        foreach ($child in @($Element.get_ChildNodes())) {
            if ($null -eq $child -or $child.get_NodeType() -ne [System.Xml.XmlNodeType]::Element) { continue }
            if ([string]::Equals($child.get_LocalName(), $name, [StringComparison]::OrdinalIgnoreCase)) {
                $value = ([string]$child.get_InnerText()).Trim()
                if ($value.Length -gt 0) { return $value }
            }
        }
    }
    return $null
}

function Get-PCDoctorBatteryElements {
    # Every element named $Name (any namespace, any case) under $Root, in
    # document order. Optionally only those whose parent is named $Parent.
    param($Root, [string]$Name, [string]$Parent)
    $found = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Root) { return , $found.ToArray() }
    $lower = $Name.ToLowerInvariant()
    $xpath = "//*[translate(local-name(), 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'abcdefghijklmnopqrstuvwxyz')='$lower']"
    foreach ($node in @($Root.SelectNodes($xpath))) {
        if ($null -eq $node) { continue }
        if ($Parent) {
            $up = $node.get_ParentNode()
            if ($null -eq $up -or -not [string]::Equals($up.get_LocalName(), $Parent, [StringComparison]::OrdinalIgnoreCase)) { continue }
        }
        $found.Add($node)
    }
    return , $found.ToArray()
}

function ConvertTo-PCDoctorBatteryMwh {
    # A capacity in mWh as the report writes it ("56000"), or $null. The
    # report writes plain integers; a grouped number ("56,000", "56.000",
    # "56 000") is read as a whole number, because a capacity with a decimal
    # fraction of a mWh is not something Windows reports. Values outside
    # 500 mWh to 500 Wh are misreads.
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $clean = ($Text -replace '\s', '')
    if ($clean -match '^[0-9]{1,3}(?:[,.\u00A0\u202F][0-9]{3})+$') { $clean = $clean -replace '[^0-9]', '' }
    if ($clean -notmatch '^[0-9]{1,12}$') { return $null }
    $value = [int64]::Parse($clean, $script:BatInvariant)
    if ($value -lt $script:BatteryMinMwh -or $value -gt $script:BatteryMaxMwh) { return $null }
    return $value
}

function ConvertTo-PCDoctorBatteryCount {
    # A whole number from 1 to 100000 (cycle count), or $null. Windows writes
    # 0 when the battery does not report its cycles, so 0 is "unknown" too.
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $clean = $Text.Trim()
    if ($clean -notmatch '^[0-9]{1,9}$') { return $null }
    $value = [int64]::Parse($clean, $script:BatInvariant)
    if ($value -lt 1 -or $value -gt 100000) { return $null }
    return [int]$value
}

function ConvertTo-PCDoctorBatterySeconds {
    # An ISO 8601 duration ("PT3H25M10S", "P1DT2H") or "hh:mm:ss" -> whole
    # seconds, or $null. Zero is "no estimate" (the report writes PT0S or
    # leaves it out for a period with no time on battery).
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $clean = $Text.Trim()
    if ($clean.Length -eq 0 -or $clean.Length -gt 40) { return $null }
    $span = $null
    if ($clean -match '^-?P') {
        try { $span = [System.Xml.XmlConvert]::ToTimeSpan($clean) } catch { $span = $null }
    } elseif ($clean -match '^[0-9]{1,3}:[0-9]{2}:[0-9]{2}$') {
        $parsed = [TimeSpan]::Zero
        if ([TimeSpan]::TryParse($clean, $script:BatInvariant, [ref]$parsed)) { $span = $parsed }
    }
    if ($null -eq $span) { return $null }
    $seconds = [int64][Math]::Round($span.TotalSeconds)
    if ($seconds -le 0 -or $seconds -gt $script:BatteryMaxRuntimeSeconds) { return $null }
    return $seconds
}

function ConvertTo-PCDoctorBatteryDate {
    # A report time ("2026-12-01T00:00:00", with or without a zone) -> the
    # date "2026-12-01", or $null. The day is enough for a history period.
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $clean = $Text.Trim()
    if ($clean -notmatch '^([0-9]{4})-([0-9]{2})-([0-9]{2})') { return $null }
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($Matches[0], 'yyyy-MM-dd', $script:BatInvariant, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) { return $null }
    return $parsed.ToString('yyyy-MM-dd', $script:BatInvariant)
}

function ConvertTo-PCDoctorBatteryTime {
    # The report's scan time -> UTC ISO 8601 to the second, or $null. A time
    # without a zone is taken as UTC (ScanTime is UTC; LocalScanTime is not
    # read).
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $parsed = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    if (-not [datetime]::TryParse($Text.Trim(), $script:BatInvariant, $styles, [ref]$parsed)) { return $null }
    return $parsed.ToString('yyyy-MM-ddTHH:mm:ssZ', $script:BatInvariant)
}

function ConvertTo-PCDoctorBatteryText {
    # A short name from the report (maker, model, chemistry): no control or
    # direction characters, scrubbed like other text from Windows, capped.
    param([string]$Text, [int]$MaxLength = 64, [string]$Serial)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text -replace '[\p{Cc}\p{Cf}]', ' '
    # The serial number is read only to be sure it is not part of the name;
    # it is never stored.
    if ($Serial -and $Serial.Trim().Length -ge 4) {
        $clean = $clean -replace [regex]::Escape($Serial.Trim()), '<serial>'
    }
    if (Get-Command -Name 'Protect-PCDoctorText' -ErrorAction SilentlyContinue) {
        $clean = Protect-PCDoctorText -Text $clean -MaxLength $MaxLength
    }
    $clean = ($clean -replace '\s{2,}', ' ').Trim()
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength).Trim() }
    if ($clean.Length -eq 0) { return $null }
    return $clean
}

function Get-PCDoctorBatteryRuntimes {
    # Battery life estimates from one element of the report: whatever its
    # attributes and descendants are called, a name with "Design" is the
    # estimate at design capacity and one with "FullCharge" at full charge;
    # "Active" is with the screen on, "Standby" in connected standby. Returns
    # an ordered dictionary of seconds (each $null when not given).
    param($Element)
    $result = [ordered]@{
        active_seconds_full_charge  = $null
        active_seconds_design       = $null
        standby_seconds_full_charge = $null
        standby_seconds_design      = $null
    }
    if ($null -eq $Element) { return $result }
    $pairs = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Generic.List[object]
    $stack.Add(@($Element, ''))
    while ($stack.Count -gt 0) {
        $top = $stack[$stack.Count - 1]
        $stack.RemoveAt($stack.Count - 1)
        $node = $top[0]
        $path = [string]$top[1]
        foreach ($attribute in @($node.get_Attributes())) {
            if ($null -ne $attribute) { $pairs.Add(@(($path + '/' + $attribute.get_LocalName()), [string]$attribute.get_Value())) }
        }
        $hasChildElement = $false
        foreach ($child in @($node.get_ChildNodes())) {
            if ($null -ne $child -and $child.get_NodeType() -eq [System.Xml.XmlNodeType]::Element) {
                $hasChildElement = $true
                if ($stack.Count -lt 200) { $stack.Add(@($child, ($path + '/' + $child.get_LocalName()))) }
            }
        }
        if (-not $hasChildElement -and -not [object]::ReferenceEquals($node, $Element)) { $pairs.Add(@($path, [string]$node.get_InnerText())) }
    }
    foreach ($pair in $pairs) {
        $name = ([string]$pair[0]).ToLowerInvariant()
        $kind = $null
        if ($name.Contains('active')) { $kind = 'active' } elseif ($name.Contains('standby')) { $kind = 'standby' }
        if (-not $kind) { continue }
        $at = $null
        if ($name.Contains('design')) { $at = 'design' } elseif ($name.Contains('fullcharge') -or $name.Contains('full_charge')) { $at = 'full_charge' }
        if (-not $at) { continue }
        $key = $kind + '_seconds_' + $at
        if ($null -ne $result[$key]) { continue }
        $result[$key] = ConvertTo-PCDoctorBatterySeconds -Text ([string]$pair[1])
    }
    return $result
}

function New-PCDoctorBatteryReportResult {
    # The battery_report object, every field empty.
    param([string]$ErrorText)
    return [ordered]@{
        source                   = 'powercfg /batteryreport'
        error                    = $(if ($ErrorText) { $ErrorText } else { $null })
        report_time              = $null
        batteries                = @()
        design_capacity_mwh      = $null
        full_charge_capacity_mwh = $null
        cycle_count              = $null
        chemistry                = $null
        capacity_history         = @()
        capacity_history_first   = $null
        capacity_history_periods = 0
        life_estimate            = $null
        life_estimate_since_install = $null
        recent_usage             = $null
    }
}

function Read-PCDoctorBatteryXml {
    # An XmlDocument from a TextReader, with DTDs refused, no resolver (so
    # nothing outside the file is ever fetched) and a size cap.
    param([System.IO.TextReader]$TextReader)
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.MaxCharactersInDocument = $script:BatteryReportMaxBytes
    $settings.MaxCharactersFromEntities = 1024
    $settings.IgnoreComments = $true
    $settings.IgnoreProcessingInstructions = $true
    $settings.CloseInput = $true
    $reader = [System.Xml.XmlReader]::Create($TextReader, $settings)
    try {
        $document = New-Object System.Xml.XmlDocument
        $document.XmlResolver = $null
        $document.Load($reader)
        # The comma: an XmlDocument is a collection of its nodes, and must not be
        # unrolled on its way out.
        return , $document
    } finally {
        $reader.Close()
    }
}

function ConvertFrom-PCDoctorBatteryReportDocument {
    # The battery_report object from a parsed report. $null when the report
    # lists no battery (a desktop, or a battery Windows does not see).
    param([System.Xml.XmlDocument]$Document)
    $result = New-PCDoctorBatteryReportResult
    $root = $Document.get_DocumentElement()
    if ($null -eq $root) { return $null }

    # ---- the batteries (never SerialNumber except to keep it out of the name)
    $batteryNodes = Get-PCDoctorBatteryElements -Root $root -Name 'Battery' -Parent 'Batteries'
    if ($batteryNodes.Count -eq 0) {
        # No Batteries parent: any Battery element that has a design capacity.
        $withCapacity = New-Object System.Collections.Generic.List[object]
        foreach ($node in (Get-PCDoctorBatteryElements -Root $root -Name 'Battery')) {
            if (Get-PCDoctorBatteryChild $node @('DesignCapacity')) { $withCapacity.Add($node) }
        }
        $batteryNodes = $withCapacity.ToArray()
    }
    $batteries = New-Object System.Collections.Generic.List[object]
    $designSum = [int64]0
    $fullSum = [int64]0
    $both = 0
    $cycles = $null
    foreach ($node in $batteryNodes) {
        if ($batteries.Count -ge $script:BatteryMaxBatteries) { break }
        $serial = Get-PCDoctorBatteryChild $node @('SerialNumber')
        $design = ConvertTo-PCDoctorBatteryMwh (Get-PCDoctorBatteryChild $node @('DesignCapacity'))
        $full = ConvertTo-PCDoctorBatteryMwh (Get-PCDoctorBatteryChild $node @('FullChargeCapacity'))
        $count = ConvertTo-PCDoctorBatteryCount (Get-PCDoctorBatteryChild $node @('CycleCount'))
        $entry = [ordered]@{
            model                    = ConvertTo-PCDoctorBatteryText -Text (Get-PCDoctorBatteryChild $node @('Id', 'Name', 'DeviceName')) -Serial $serial
            manufacturer             = ConvertTo-PCDoctorBatteryText -Text (Get-PCDoctorBatteryChild $node @('Manufacturer', 'ManufactureName')) -Serial $serial
            chemistry                = ConvertTo-PCDoctorBatteryText -Text (Get-PCDoctorBatteryChild $node @('Chemistry')) -MaxLength 16 -Serial $serial
            design_capacity_mwh      = $design
            full_charge_capacity_mwh = $full
            cycle_count              = $count
        }
        $batteries.Add($entry)
        if ($null -ne $design -and $null -ne $full) {
            $designSum += $design
            $fullSum += $full
            $both++
        }
        if ($null -ne $count -and ($null -eq $cycles -or $count -gt $cycles)) { $cycles = $count }
    }
    if ($batteries.Count -eq 0) { return $null }
    $result['batteries'] = $batteries.ToArray()
    if ($both -gt 0) {
        $result['design_capacity_mwh'] = $designSum
        $result['full_charge_capacity_mwh'] = $fullSum
    }
    $result['cycle_count'] = $cycles
    $result['chemistry'] = $batteries[0]['chemistry']

    # ---- when the report was made
    $scan = Get-PCDoctorBatteryElements -Root $root -Name 'ScanTime'
    if ($scan.Count -gt 0) { $result['report_time'] = ConvertTo-PCDoctorBatteryTime ([string]$scan[0].get_InnerText()) }

    # ---- capacity history: one entry per period (days, then weeks further back)
    $periods = New-Object System.Collections.Generic.List[object]
    foreach ($node in (Get-PCDoctorBatteryElements -Root $root -Name 'HistoryEntry')) {
        $design = ConvertTo-PCDoctorBatteryMwh (Get-PCDoctorBatteryChild $node @('DesignCapacity'))
        $full = ConvertTo-PCDoctorBatteryMwh (Get-PCDoctorBatteryChild $node @('FullChargeCapacity'))
        if ($null -eq $design -or $null -eq $full) { continue }
        $periods.Add([ordered]@{
            start                    = ConvertTo-PCDoctorBatteryDate (Get-PCDoctorBatteryChild $node @('StartDate', 'LocalStartDate'))
            end                      = ConvertTo-PCDoctorBatteryDate (Get-PCDoctorBatteryChild $node @('EndDate', 'LocalEndDate'))
            design_capacity_mwh      = $design
            full_charge_capacity_mwh = $full
            cycle_count              = ConvertTo-PCDoctorBatteryCount (Get-PCDoctorBatteryChild $node @('CycleCount'))
        })
    }
    $result['capacity_history_periods'] = $periods.Count
    if ($periods.Count -gt 0) {
        $from = 0
        if ($periods.Count -gt $script:BatteryHistoryKept) { $from = $periods.Count - $script:BatteryHistoryKept }
        $kept = New-Object System.Collections.Generic.List[object]
        for ($i = $from; $i -lt $periods.Count; $i++) { $kept.Add($periods[$i]) }
        $result['capacity_history'] = $kept.ToArray()
        # The oldest period, for the long-term trend, when it is not already kept.
        if ($from -gt 0) { $result['capacity_history_first'] = $periods[0] }
    }

    # ---- battery life estimates: the latest period with a full-charge
    # estimate, and the one since Windows was installed
    $latest = $null
    foreach ($node in (Get-PCDoctorBatteryElements -Root $root -Name 'BatteryLifeEstimate')) {
        $times = Get-PCDoctorBatteryRuntimes -Element $node
        if ($null -ne $times['active_seconds_full_charge']) {
            $times['period_end'] = ConvertTo-PCDoctorBatteryDate (Get-PCDoctorBatteryChild $node @('EndDate', 'LocalEndDate'))
            $latest = $times
        }
    }
    $result['life_estimate'] = $latest
    $overall = Get-PCDoctorBatteryElements -Root $root -Name 'RuntimeEstimates'
    if ($overall.Count -gt 0) {
        $times = Get-PCDoctorBatteryRuntimes -Element $overall[0]
        if ($null -ne $times['active_seconds_full_charge'] -or $null -ne $times['active_seconds_design']) {
            $result['life_estimate_since_install'] = $times
        }
    }

    # ---- recent usage: counts only (when the PC was on, asleep, on battery)
    $usage = Get-PCDoctorBatteryElements -Root $root -Name 'UsageEntry'
    if ($usage.Count -gt 0) {
        $onBattery = 0
        $onAc = 0
        $active = 0
        $sleep = 0
        $other = 0
        $activeOnBattery = 0
        $first = $null
        $last = $null
        foreach ($node in $usage) {
            $ac = Get-PCDoctorBatteryChild $node @('Ac', 'AcOnline', 'PowerSource')
            $isBattery = $null
            if ($null -ne $ac) {
                $lower = $ac.ToLowerInvariant()
                if ($lower -in @('0', 'false', 'dc', 'battery')) { $isBattery = $true; $onBattery++ }
                elseif ($lower -in @('1', 'true', 'ac')) { $isBattery = $false; $onAc++ }
            }
            $type = ([string](Get-PCDoctorBatteryChild $node @('EntryType', 'Type', 'State'))).ToLowerInvariant()
            if ($type.Contains('active')) {
                $active++
                if ($isBattery -eq $true) { $activeOnBattery++ }
            } elseif ($type.Contains('suspend') -or $type.Contains('standby') -or $type.Contains('sleep') -or $type.Contains('hibernat')) {
                $sleep++
            } else {
                $other++
            }
            $day = ConvertTo-PCDoctorBatteryDate (Get-PCDoctorBatteryChild $node @('Timestamp', 'LocalTimestamp'))
            if ($day) {
                if ($null -eq $first -or [string]::CompareOrdinal($day, $first) -lt 0) { $first = $day }
                if ($null -eq $last -or [string]::CompareOrdinal($day, $last) -gt 0) { $last = $day }
            }
        }
        $result['recent_usage'] = [ordered]@{
            entries           = $usage.Count
            on_battery        = $onBattery
            on_ac             = $onAc
            active            = $active
            active_on_battery = $activeOnBattery
            sleep             = $sleep
            other             = $other
            first_day         = $first
            last_day          = $last
        }
    }
    return $result
}

function ConvertFrom-PCDoctorBatteryReportSafely {
    # ConvertFrom-PCDoctorBatteryReportDocument, but a report of a shape it
    # cannot handle gives a result with an error instead of stopping the run.
    param([System.Xml.XmlDocument]$Document)
    try { return (ConvertFrom-PCDoctorBatteryReportDocument -Document $Document) }
    catch { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report had a shape PC Doctor could not read') }
}

function ConvertFrom-PCDoctorBatteryReportXml {
    # The battery_report object from the report's XML text (tests, and the
    # file once read). Bad or oversized XML gives a result with an error.
    param([string]$Xml)
    if ([string]::IsNullOrEmpty($Xml)) { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report was empty') }
    if ($Xml.Length -gt $script:BatteryReportMaxBytes) { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report was too big to read') }
    try {
        $document = Read-PCDoctorBatteryXml -TextReader (New-Object System.IO.StringReader($Xml))
    } catch {
        return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report could not be read as XML')
    }
    return (ConvertFrom-PCDoctorBatteryReportSafely -Document $document)
}

function ConvertFrom-PCDoctorBatteryReportFile {
    # The same from the file powercfg wrote (size checked before reading).
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report file was a link') }
    if ($item.Length -gt $script:BatteryReportMaxBytes) { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report was too big to read') }
    if ($item.Length -eq 0) { return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report was empty') }
    $stream = $null
    try {
        # StreamReader detects the encoding from the byte-order mark (powercfg
        # writes UTF-8 or UTF-16).
        $stream = New-Object System.IO.StreamReader($Path, $true)
        $document = Read-PCDoctorBatteryXml -TextReader $stream
    } catch {
        if ($stream) { $stream.Dispose() }
        return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report could not be read as XML')
    }
    return (ConvertFrom-PCDoctorBatteryReportSafely -Document $document)
}

function New-PCDoctorBatteryFolder {
    # A new, empty folder for powercfg's file. As administrator, one only
    # Administrators and SYSTEM can open (New-PCDoctorSecureFolder), so no
    # other program can swap the file before it is read; otherwise a new
    # folder in the user's own Temp, refused if it is a link.
    if (Test-PCDoctorAdmin) { return (New-PCDoctorSecureFolder -Prefix 'pcdoctor-battery') }
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ('pcdoctor-battery-' + [guid]::NewGuid().ToString('N'))
    $null = [System.IO.Directory]::CreateDirectory($path)
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'the battery report folder is a link' }
    return $path
}

function Get-PCDoctorBatteryReport {
    # Runs Windows' battery report and returns the battery_report object for
    # specs.json: $null when it lists no battery, an object with "error" set
    # when the report could not be made or read. The report file is always
    # deleted. powercfg /batteryreport does not need administrator rights as
    # far as known; if a Windows version refuses it, the result says so.
    $folder = $null
    try {
        $folder = New-PCDoctorBatteryFolder
        $file = Join-Path $folder 'battery-report.xml'
        $null = Invoke-PCDoctorSystemTool -Name 'powercfg.exe' -ArgumentList @('/batteryreport', '/output', $file, '/xml')
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            $why = 'powercfg wrote no battery report'
            if (-not (Test-PCDoctorAdmin)) { $why += ' (not running as administrator)' }
            return (New-PCDoctorBatteryReportResult -ErrorText $why)
        }
        return (ConvertFrom-PCDoctorBatteryReportFile -Path $file)
    } catch {
        return (New-PCDoctorBatteryReportResult -ErrorText 'the battery report could not be made')
    } finally {
        if ($folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Export-ModuleMember -Function *-PCDoctor*
