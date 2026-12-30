[CmdletBinding()]
param(
    [ValidateSet("Sync", "Doctor")]
    [string]$Command = "Sync",

    [string[]]$Client,

    [switch]$DryRun,

    [switch]$RepairLinks,

    [ValidateSet("All", "Skills", "Rules")]
    [string]$Scope = "All",

    [string]$ManifestPath,

    [string]$LocalConfigPath,

    [string[]]$LegacySourcePaths
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Expand-PortablePath {
    param(
        [Parameter(Mandatory)]
        [string]$PathValue,
        [Parameter(Mandatory)]
        [string]$BasePath
    )

    $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if ($PathValue -eq "~") {
        return [System.IO.Path]::GetFullPath($userProfile)
    }
    if ($PathValue.StartsWith("~/") -or $PathValue.StartsWith("~\")) {
        $suffix = $PathValue.Substring(2).Replace("/", [System.IO.Path]::DirectorySeparatorChar)
        return [System.IO.Path]::GetFullPath((Join-Path $userProfile $suffix))
    }
    if ([System.IO.Path]::IsPathRooted($PathValue)) {
        return [System.IO.Path]::GetFullPath($PathValue)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $BasePath $PathValue))
}

function Normalize-MachineId {
    param([string]$Value)

    $normalized = $Value.Trim().ToLowerInvariant() -replace "[^a-z0-9._-]", "-"
    $normalized = $normalized.Trim([char[]]@("-", ".", "_"))
    if (-not $normalized) {
        throw "machine_id is empty after normalization"
    }
    if ($normalized.Length -gt 64) {
        throw "machine_id must be 64 characters or fewer"
    }
    return $normalized
}

function Get-ObjectProperty {
    param(
        [Parameter(Mandatory)]
        [object]$Object,
        [Parameter(Mandatory)]
        [string]$Name
    )

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function Get-NormalizedPath {
    param([Parameter(Mandatory)][string]$PathValue)

    return [System.IO.Path]::GetFullPath($PathValue).TrimEnd([char[]]@(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ))
}

function Get-LinkTarget {
    param([Parameter(Mandatory)][System.IO.FileSystemInfo]$Item)

    if (-not ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        return $null
    }
    $rawTarget = @($Item.Target) | Select-Object -First 1
    if (-not $rawTarget) {
        return $null
    }
    if ($rawTarget.StartsWith("\??\")) {
        $rawTarget = $rawTarget.Substring(4)
    } elseif ($rawTarget.StartsWith("\\?\")) {
        $rawTarget = $rawTarget.Substring(4)
    }
    if (-not [System.IO.Path]::IsPathRooted($rawTarget)) {
        $rawTarget = Join-Path (Split-Path -Parent $Item.FullName) $rawTarget
    }
    return Get-NormalizedPath $rawTarget
}

function Test-SamePath {
    param(
        [Parameter(Mandatory)][string]$Left,
        [Parameter(Mandatory)][string]$Right
    )

    return [string]::Equals(
        (Get-NormalizedPath $Left),
        (Get-NormalizedPath $Right),
        [System.StringComparison]::OrdinalIgnoreCase
    )
}

function Assert-SafeClientRoot {
    param(
        [Parameter(Mandatory)][string]$ClientRoot,
        [Parameter(Mandatory)][string]$SourceRoot
    )

    $normalizedRoot = Get-NormalizedPath $ClientRoot
    $volumeRoot = Get-NormalizedPath ([System.IO.Path]::GetPathRoot($normalizedRoot))
    if (Test-SamePath $normalizedRoot $volumeRoot) {
        throw "Refusing to use a filesystem root as a client root: $normalizedRoot"
    }

    $userProfile = Get-NormalizedPath ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile))
    if (Test-SamePath $normalizedRoot $userProfile) {
        throw "Refusing to use the user profile itself as a client root: $normalizedRoot"
    }

    $normalizedSource = Get-NormalizedPath $SourceRoot
    $sourcePrefix = $normalizedSource + [System.IO.Path]::DirectorySeparatorChar
    if ((Test-SamePath $normalizedRoot $normalizedSource) -or
        $normalizedRoot.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to create client links inside the source repository: $normalizedRoot"
    }
}

function Remove-ExistingLink {
    param([Parameter(Mandatory)][string]$LinkPath)

    $item = Get-Item -LiteralPath $LinkPath -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to remove a non-link path: $LinkPath"
    }
    if ($item.PSIsContainer) {
        [System.IO.Directory]::Delete($item.FullName)
    } else {
        [System.IO.File]::Delete($item.FullName)
    }
}

function Normalize-ManagedText {
    param([AllowEmptyString()][string]$Value)

    return (($Value -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd("`n")
}

function Get-ManagedRuleMarkers {
    param([Parameter(Mandatory)][string]$Name)

    return [PSCustomObject]@{
        Begin = "<!-- BEGIN claude_skills:$Name -->"
        End = "<!-- END claude_skills:$Name -->"
    }
}

function Get-PreferredNewline {
    param([AllowEmptyString()][string]$Value)

    if ($Value.Contains("`r`n")) {
        return "`r`n"
    }
    return "`n"
}

function Get-MarkerMatches {
    param(
        [AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Marker
    )

    $pattern = "(?m)^" + [regex]::Escape($Marker) + "(?=\r?$)"
    return @([regex]::Matches($Content, $pattern))
}

function New-ManagedRuleBlock {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$SourceContent,
        [Parameter(Mandatory)][string]$Newline
    )

    $markers = Get-ManagedRuleMarkers $Name
    $body = (Normalize-ManagedText $SourceContent).Replace("`n", $Newline)
    return $markers.Begin + $Newline + $body + $Newline + $markers.End
}

function Assert-ManagedRuleSourceMarkerHygiene {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$SourceContent,
        [AllowEmptyCollection()][string[]]$LegacyNames = @()
    )

    $markers = Get-ManagedRuleMarkers $Name
    if (@(Get-MarkerMatches -Content $SourceContent -Marker $markers.Begin).Count -gt 0 -or
        @(Get-MarkerMatches -Content $SourceContent -Marker $markers.End).Count -gt 0) {
        throw "Managed rule source contains its own markers: $Name"
    }
    foreach ($legacyName in @($LegacyNames)) {
        if (-not $legacyName) { continue }
        $legacyMarkers = Get-ManagedRuleMarkers $legacyName
        if (@(Get-MarkerMatches -Content $SourceContent -Marker $legacyMarkers.Begin).Count -gt 0 -or
            @(Get-MarkerMatches -Content $SourceContent -Marker $legacyMarkers.End).Count -gt 0) {
            throw "Managed rule source contains legacy markers: $Name -> $legacyName"
        }
    }
}

function Measure-AntigravityManagedBlockBytes {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$BodyLf
    )

    $markers = Get-ManagedRuleMarkers $Name
    $trimmed = Normalize-ManagedText $BodyLf
    $crlfBody = $trimmed.Replace("`n", "`r`n")
    $expanded = $markers.Begin + "`r`n" + $crlfBody + "`r`n" + $markers.End + "`r`n"
    return [System.Text.Encoding]::UTF8.GetByteCount($expanded)
}

function Split-MarkdownH2Sections {
    param([Parameter(Mandatory)][string]$SourceContent)

    $normalized = Normalize-ManagedText $SourceContent
    if (-not $normalized) {
        throw "Managed rule source is empty"
    }
    $lines = $normalized.Split([char]"`n")
    $sections = New-Object "System.Collections.Generic.List[string]"
    $current = New-Object "System.Collections.Generic.List[string]"
    $inFence = $false
    $fenceChar = ""
    $fenceLen = 0

    foreach ($line in $lines) {
        if ($line -match '^\s*(`{3,}|~{3,})') {
            $marker = $Matches[1]
            if (-not $inFence) {
                $inFence = $true
                $fenceChar = $marker.Substring(0, 1)
                $fenceLen = $marker.Length
            } elseif ($marker.Substring(0, 1) -ceq $fenceChar -and $marker.Length -ge $fenceLen) {
                $inFence = $false
            }
            $current.Add($line)
            continue
        }
        if ((-not $inFence) -and $line.StartsWith("## ", [System.StringComparison]::Ordinal) -and $current.Count -gt 0) {
            $sections.Add(($current.ToArray() -join "`n"))
            $current.Clear()
            $current.Add($line)
        } else {
            $current.Add($line)
        }
    }
    if ($current.Count -gt 0) {
        $sections.Add(($current.ToArray() -join "`n"))
    }
    return $sections.ToArray()
}

function Get-AntigravityRuleShards {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$SourceContent,
        [int]$MaxShardBytes = 18000,
        [int]$HardLimitBytes = 24000
    )

    if ($MaxShardBytes -lt 200 -or $MaxShardBytes -ge $HardLimitBytes) {
        throw "Invalid max_shard_bytes ($MaxShardBytes) for ${Name}: must be between 200 and $($HardLimitBytes - 1)"
    }

    $sections = @(Split-MarkdownH2Sections -SourceContent $SourceContent)
    $shards = New-Object "System.Collections.Generic.List[string]"
    $buffer = ""

    foreach ($sec in $sections) {
        $singleBytes = Measure-AntigravityManagedBlockBytes -Name $Name -BodyLf $sec
        if ($singleBytes -ge $HardLimitBytes) {
            $firstLine = if ($Name.StartsWith("local-")) { "[private]" } else { ($sec.Split([char]"`n"))[0] }
            throw "Single section '$firstLine' in managed rule '$Name' expands to $singleBytes bytes (>= $HardLimitBytes Antigravity single-file limit)"
        }
        if (-not $buffer) {
            $buffer = $sec
        } else {
            $candidate = $buffer + "`n" + $sec
            $candBytes = Measure-AntigravityManagedBlockBytes -Name $Name -BodyLf $candidate
            if ($candBytes -le $MaxShardBytes) {
                $buffer = $candidate
            } else {
                $shards.Add((Normalize-ManagedText $buffer))
                $buffer = $sec
            }
        }
    }
    if ($buffer) {
        $shards.Add((Normalize-ManagedText $buffer))
    }
    if ($shards.Count -eq 0 -or $shards.Count -gt 99) {
        throw "Unexpected Antigravity shard count ($($shards.Count)) for rule: $Name"
    }
    return $shards.ToArray()
}

# Only the local config can supply external sources. Output locations stay in the manifest.
function Get-LocalRules {
    if (-not $localConfig) { return }
    $prop = $localConfig.PSObject.Properties["local_rules"]
    if ($null -eq $prop) { return }
    if ($prop.Value -isnot [array]) { throw "local_rules must be an array" }
    $templates = @(Get-ObjectProperty $manifest "local_rule_targets" | Where-Object { $_ })
    $known = @($templates | ForEach-Object { $_.client })
    $seen = @{}
    foreach ($entry in $prop.Value) {
        if ($entry -isnot [PSCustomObject]) { throw "Each local_rules entry must be an object" }
        $name = Get-ObjectProperty $entry "name"
        $source = Get-ObjectProperty $entry "source"
        if ($name -isnot [string] -or $name -cnotmatch '^[a-z0-9][a-z0-9-]{0,43}\z' -or $seen.ContainsKey($name)) {
            throw "Invalid or duplicate local rule name: $name"
        }
        $seen[$name] = $true
        if ($source -isnot [string] -or -not $source.Trim() -or $source -match '[\x00-\x1f]') {
            throw "Invalid local rule source: $name"
        }
        $enabled = $entry.PSObject.Properties["enabled"]
        if ($null -ne $enabled -and $enabled.Value -isnot [bool]) { throw "Invalid local rule enabled: $name" }
        $platforms = @("windows", "linux")
        $clients = $known
        foreach ($key in @("platforms", "targets")) {
            $field = $entry.PSObject.Properties[$key]
            if ($null -eq $field) { continue }
            $allowed = if ($key -eq "targets") { $known } else { $platforms }
            if ($field.Value -isnot [array] -or $field.Value.Count -eq 0) { throw "Invalid local rule $key for $name" }
            foreach ($value in $field.Value) {
                if ($value -isnot [string] -or $allowed -cnotcontains $value) { throw "Invalid local rule $key for $name" }
            }
            if ($key -eq "targets") { $clients = $field.Value } else { $platforms = $field.Value }
        }
        if (($null -ne $enabled -and -not $enabled.Value) -or $platforms -notcontains $platformName) { continue }
        if (-not $known.Count) { throw "Manifest must declare local_rule_targets for local_rules" }
        $targets = foreach ($template in $templates) {
            if ($clients -contains $template.client) {
                [PSCustomObject]@{ client = $template.client; mode = $template.mode; path = $template.path.Replace("{name}", $name) }
            }
        }
        [PSCustomObject]@{ name = "local-$name"; source = $source; platforms = $platforms; targets = @($targets) }
    }
}

function Assert-SeparateRuleBlocks {
    param([string]$Content, [string]$Path)
    $open = $null
    $seen = @{}
    foreach ($match in [regex]::Matches($Content, '(?m)^<!-- (BEGIN|END) claude_skills:([^ \r\n]+) -->\r?$')) {
        $id = $match.Groups[2].Value
        if ($match.Groups[1].Value -eq "BEGIN" -and -not $open -and -not $seen.ContainsKey($id)) {
            $open = $id
            $seen[$id] = $true
        } elseif ($match.Groups[1].Value -eq "END" -and $open -ceq $id) {
            $open = $null
        } else { throw "Malformed or overlapping managed blocks in $Path" }
    }
    if ($open) { throw "Unclosed managed block in $Path" }
}

function Get-ManagedRulePlan {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Client,
        [Parameter(Mandatory)][string]$Mode,
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$SourceContent,
        [Parameter(Mandatory)][string]$Description,
        [string]$PlannedContent,
        [AllowEmptyString()][string]$LegacyExactContent,
        [AllowEmptyCollection()][string[]]$LegacyNames = @()
    )

    Assert-ManagedRuleSourceMarkerHygiene -Name $Name -SourceContent $SourceContent -LegacyNames $LegacyNames
    $markers = Get-ManagedRuleMarkers $Name

    $existing = Get-Item -LiteralPath $TargetPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing -and -not $PlannedContent) {
        $newline = "`n"
        $block = New-ManagedRuleBlock -Name $Name -SourceContent $SourceContent -Newline $newline
        if ($Mode -eq "cursor_mdc") {
            $desired = "---${newline}description: ${Description}${newline}alwaysApply: true${newline}---${newline}$block$newline"
        } else {
            $desired = "$block$newline"
        }
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "MissingFile"
            DesiredContent = $desired
            Detail = "target file does not exist"
        }
    }

    if ($null -ne $existing -and ($existing.PSIsContainer -or
        ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint))) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "UnsafeTarget"
            DesiredContent = $null
            Detail = "target is a directory or reparse point"
        }
    }

    $content = if ($PlannedContent) { $PlannedContent } else { [System.IO.File]::ReadAllText($TargetPath) }
    if ($localRules.Count -and $Mode -eq "managed_block" -and -not $PlannedContent) {
        Assert-SeparateRuleBlocks $content $TargetPath
    }
    $newline = Get-PreferredNewline $content
    $block = New-ManagedRuleBlock -Name $Name -SourceContent $SourceContent -Newline $newline
    $beginMatches = @(Get-MarkerMatches -Content $content -Marker $markers.Begin)
    $endMatches = @(Get-MarkerMatches -Content $content -Marker $markers.End)

    if ($Mode -eq "cursor_mdc") {
        $expected = "---${newline}description: ${Description}${newline}alwaysApply: true${newline}---${newline}$block$newline"
        if ((Normalize-ManagedText $content) -ceq (Normalize-ManagedText $expected)) {
            $state = "Current"
            $detail = "generated Cursor rule is current"
        } elseif ($beginMatches.Count -eq 1 -and $endMatches.Count -eq 1 -and
            $beginMatches[0].Index -lt $endMatches[0].Index) {
            $state = "Stale"
            $detail = "generated Cursor rule differs from source"
        } elseif ($beginMatches.Count -eq 0 -and $endMatches.Count -eq 0) {
            $state = "UnmanagedFile"
            $detail = "dedicated Cursor rule exists without managed markers"
        } else {
            $state = "Malformed"
            $detail = "managed markers are missing, duplicated, or out of order"
        }
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = $state
            DesiredContent = if ($state -in @("Current", "Stale")) { $expected } else { $null }
            Detail = $detail
        }
    }

    if ($Mode -ne "managed_block") {
        throw "Unsupported managed rule mode: $Mode"
    }

    if ($LegacyExactContent -and
        (Normalize-ManagedText $content) -ceq (Normalize-ManagedText $LegacyExactContent)) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "Legacy"
            DesiredContent = "$block$newline"
            Detail = "exact legacy bootstrap will be replaced"
        }
    }

    $hasAnyLegacyMarker = $false
    $hasMalformedLegacy = $false
    $validLegacyMatches = @()
    foreach ($legacyName in @($LegacyNames)) {
        if (-not $legacyName) { continue }
        $legacyMarkers = Get-ManagedRuleMarkers $legacyName
        $legBegin = @(Get-MarkerMatches -Content $content -Marker $legacyMarkers.Begin)
        $legEnd = @(Get-MarkerMatches -Content $content -Marker $legacyMarkers.End)
        if ($legBegin.Count -eq 0 -and $legEnd.Count -eq 0) {
            continue
        }
        $hasAnyLegacyMarker = $true
        if ($legBegin.Count -eq 1 -and $legEnd.Count -eq 1 -and
            $legBegin[0].Index -lt $legEnd[0].Index) {
            $validLegacyMatches += [PSCustomObject]@{
                Name = $legacyName
                Begin = $legBegin[0]
                End = $legEnd[0]
            }
        } else {
            $hasMalformedLegacy = $true
        }
    }

    if ($beginMatches.Count -eq 0 -and $endMatches.Count -eq 0) {
        if ($hasMalformedLegacy -or $validLegacyMatches.Count -gt 1) {
            return [PSCustomObject]@{
                Name = $Name
                Client = $Client
                Mode = $Mode
                TargetPath = $TargetPath
                State = "Malformed"
                DesiredContent = $null
                Detail = "legacy managed markers are missing, duplicated, or out of order"
            }
        }
        if ($validLegacyMatches.Count -eq 1) {
            $leg = $validLegacyMatches[0]
            $replaceStart = $leg.Begin.Index
            $replaceEnd = $leg.End.Index + $leg.End.Length
            $desired = $content.Substring(0, $replaceStart) + $block + $content.Substring($replaceEnd)
            return [PSCustomObject]@{
                Name = $Name
                Client = $Client
                Mode = $Mode
                TargetPath = $TargetPath
                State = "Legacy"
                DesiredContent = $desired
                Detail = "legacy managed block 'claude_skills:$($leg.Name)' will be upgraded in-place to 'claude_skills:$Name'"
            }
        }
        if ($content.Length -eq 0) {
            $desired = "$block$newline"
        } elseif ($content.EndsWith("$newline$newline")) {
            $desired = $content + $block + $newline
        } elseif ($content.EndsWith($newline)) {
            $desired = $content + $newline + $block + $newline
        } else {
            $desired = $content + $newline + $newline + $block + $newline
        }
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "Unmanaged"
            DesiredContent = $desired
            Detail = "managed block will be appended after existing local content"
        }
    }

    if ($hasAnyLegacyMarker) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "both current and legacy managed markers exist in target file"
        }
    }

    if ($beginMatches.Count -ne 1 -or $endMatches.Count -ne 1 -or
        $beginMatches[0].Index -ge $endMatches[0].Index) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $TargetPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "managed markers are missing, duplicated, or out of order"
        }
    }

    $replaceStart = $beginMatches[0].Index
    $replaceEnd = $endMatches[0].Index + $endMatches[0].Length
    $desired = $content.Substring(0, $replaceStart) + $block + $content.Substring($replaceEnd)
    $currentBlock = $content.Substring($replaceStart, $replaceEnd - $replaceStart)
    $state = if ((Normalize-ManagedText $currentBlock) -ceq (Normalize-ManagedText $block)) {
        "Current"
    } else {
        "Stale"
    }
    return [PSCustomObject]@{
        Name = $Name
        Client = $Client
        Mode = $Mode
        TargetPath = $TargetPath
        State = $state
        DesiredContent = $desired
        Detail = if ($state -eq "Current") { "managed block is current" } else { "managed block differs from source" }
    }
}

function Get-LegacyManagedFilePlan {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Client,
        [Parameter(Mandatory)][string]$Mode,
        [Parameter(Mandatory)][string]$LegacyPath,
        [AllowEmptyCollection()][string[]]$AllowedMarkerNames = @()
    )

    $existing = Get-Item -LiteralPath $LegacyPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        return $null
    }
    if ($existing.PSIsContainer -or
        ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "LegacyUnmanagedSkipped"
            DesiredContent = $null
            Detail = "legacy rule path is a directory or reparse point; leaving untouched"
        }
    }

    $content = [System.IO.File]::ReadAllText($LegacyPath)
    $validMatches = @()
    $hasMalformed = $false
    $checkedNames = @()
    foreach ($markerName in @($AllowedMarkerNames)) {
        if (-not $markerName -or ($checkedNames -contains $markerName)) { continue }
        $checkedNames += $markerName
        $candidateMarkers = Get-ManagedRuleMarkers $markerName
        $legBegin = @(Get-MarkerMatches -Content $content -Marker $candidateMarkers.Begin)
        $legEnd = @(Get-MarkerMatches -Content $content -Marker $candidateMarkers.End)
        if ($legBegin.Count -eq 0 -and $legEnd.Count -eq 0) {
            continue
        }
        if ($legBegin.Count -eq 1 -and $legEnd.Count -eq 1 -and
            $legBegin[0].Index -lt $legEnd[0].Index) {
            $validMatches += $markerName
        } else {
            $hasMalformed = $true
        }
    }

    if ($hasMalformed -or $validMatches.Count -gt 1) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "legacy managed rule file has malformed or duplicate managed markers"
        }
    }
    if ($validMatches.Count -eq 1) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "LegacyCleanup"
            DesiredContent = $null
            Detail = "legacy managed rule file 'claude_skills:$($validMatches[0])' should be removed"
        }
    }
    return [PSCustomObject]@{
        Name = $Name
        Client = $Client
        Mode = $Mode
        TargetPath = $LegacyPath
        State = "LegacyUnmanagedSkipped"
        DesiredContent = $null
        Detail = "legacy rule path has no managed markers; leaving untouched"
    }
}

function Get-LegacyBlockStripPlan {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Client,
        [Parameter(Mandatory)][string]$Mode,
        [Parameter(Mandatory)][string]$LegacyPath,
        [AllowEmptyCollection()][string[]]$AllowedMarkerNames = @()
    )

    $existing = Get-Item -LiteralPath $LegacyPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        return $null
    }
    if ($existing.PSIsContainer -or
        ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "LegacyUnmanagedSkipped"
            DesiredContent = $null
            Detail = "legacy block rule path is a directory or reparse point; leaving untouched"
        }
    }

    $content = [System.IO.File]::ReadAllText($LegacyPath)
    $newline = Get-PreferredNewline $content
    $validBlocks = @()
    $hasMalformed = $false
    $checkedNames = @()
    foreach ($markerName in @($AllowedMarkerNames)) {
        if (-not $markerName -or ($checkedNames -contains $markerName)) { continue }
        $checkedNames += $markerName
        $candidateMarkers = Get-ManagedRuleMarkers $markerName
        $beg = @(Get-MarkerMatches -Content $content -Marker $candidateMarkers.Begin)
        $end = @(Get-MarkerMatches -Content $content -Marker $candidateMarkers.End)
        if ($beg.Count -eq 0 -and $end.Count -eq 0) {
            continue
        }
        if ($beg.Count -eq 1 -and $end.Count -eq 1 -and $beg[0].Index -lt $end[0].Index) {
            $validBlocks += [PSCustomObject]@{
                Name = $markerName
                Begin = $beg[0]
                End = $end[0]
            }
        } else {
            $hasMalformed = $true
        }
    }

    if ($hasMalformed -or $validBlocks.Count -gt 1) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "legacy block file has malformed, duplicated, or mixed managed markers"
        }
    }

    if ($validBlocks.Count -eq 0) {
        # Pure machine-private rule file with no managed markers; completely healthy.
        return $null
    }

    $matched = $validBlocks[0]
    $before = $content.Substring(0, $matched.Begin.Index)
    $after = $content.Substring($matched.End.Index + $matched.End.Length)
    $beforeHasText = $before.Trim().Length -gt 0
    $afterHasText = $after.Trim().Length -gt 0

    if ((-not $beforeHasText) -and (-not $afterHasText)) {
        return [PSCustomObject]@{
            Name = $Name
            Client = $Client
            Mode = $Mode
            TargetPath = $LegacyPath
            State = "LegacyCleanup"
            DesiredContent = $null
            Detail = "legacy managed-only rule file 'claude_skills:$($matched.Name)' should be removed"
        }
    }

    if ($beforeHasText -and (-not $afterHasText)) {
        $stripped = $before.TrimEnd([char[]]@("`r", "`n")) + $newline
    } elseif ((-not $beforeHasText) -and $afterHasText) {
        $stripped = $after.TrimStart([char[]]@("`r", "`n"))
    } else {
        $stripped = $before.TrimEnd([char[]]@("`r", "`n")) + $newline + $newline + $after.TrimStart([char[]]@("`r", "`n"))
    }

    return [PSCustomObject]@{
        Name = $Name
        Client = $Client
        Mode = $Mode
        TargetPath = $LegacyPath
        State = "LegacyBlockStrip"
        DesiredContent = $stripped
        Detail = "legacy managed block 'claude_skills:$($matched.Name)' should be stripped while preserving local content"
    }
}

function Get-AntigravityRuleHeader {
    param([string]$Description, [int]$Part, [int]$Total, [string]$Newline)
    return "---${Newline}trigger: always_on${Newline}description: `"$Description (part $Part/$Total)`"${Newline}---$Newline"
}

function Get-AntigravityRulesDirPlans {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Client,
        [Parameter(Mandatory)][string]$TargetDir,
        [Parameter(Mandatory)][string]$FilePrefix,
        [Parameter(Mandatory)][string]$SourceContent,
        [Parameter(Mandatory)][string]$Description,
        [int]$MaxShardBytes = 18000,
        [switch]$LocalRule,
        [AllowEmptyCollection()][string[]]$LegacyNames = @()
    )

    Assert-ManagedRuleSourceMarkerHygiene -Name $Name -SourceContent $SourceContent -LegacyNames $LegacyNames
    if ($FilePrefix -notmatch "^[a-z0-9][a-z0-9_-]{0,63}$") {
        throw "Invalid Antigravity rule file_prefix: $FilePrefix"
    }

    $dirItem = Get-Item -LiteralPath $TargetDir -Force -ErrorAction SilentlyContinue
    if ($null -ne $dirItem) {
        if ((-not $dirItem.PSIsContainer) -or ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            $unsafePlan = [PSCustomObject]@{
                Name = $Name
                Client = $Client
                Mode = "antigravity_rules_dir"
                TargetPath = $TargetDir
                State = "UnsafeTarget"
                DesiredContent = $null
                Detail = "target rules directory is a regular file or reparse point"
            }
            return [PSCustomObject]@{
                RulePlans = @($unsafePlan)
                CleanupPlans = @()
                ShardPaths = @()
            }
        }
    }

    # Reserve room for the full CRLF frontmatter including the largest part number (99/99).
    $limit = 24000
    if ($LocalRule) {
        $header = Get-AntigravityRuleHeader $Description 99 99 "`r`n"
        $limit -= [Text.Encoding]::UTF8.GetByteCount($header)
    }
    $shards = @(Get-AntigravityRuleShards -Name $Name -SourceContent $SourceContent -MaxShardBytes $MaxShardBytes -HardLimitBytes $limit)
    $total = $shards.Count
    $rulePlans = @()
    $cleanupPlans = @()
    $shardPaths = @()
    $desiredNamesLower = @{}
    $allAllowedMarkerNames = @($Name) + @($LegacyNames)

    for ($i = 0; $i -lt $total; $i += 1) {
        $partNum = $i + 1
        $partLabel = $partNum.ToString("D2")
        $fileName = "$FilePrefix-$partLabel.md"
        $desiredNamesLower[$fileName.ToLowerInvariant()] = $true
        $shardPath = Join-Path $TargetDir $fileName
        $shardPaths += $shardPath

        $existing = Get-Item -LiteralPath $shardPath -Force -ErrorAction SilentlyContinue
        if ($null -eq $existing) {
            $newline = "`n"
            $block = New-ManagedRuleBlock -Name $Name -SourceContent $shards[$i] -Newline $newline
            $expected = (Get-AntigravityRuleHeader $Description $partNum $total $newline) + $block + $newline
            $rulePlans += [PSCustomObject]@{
                Name = "$Name[$partLabel/$($total.ToString('D2'))]"
                Client = $Client
                Mode = "antigravity_rules_dir"
                TargetPath = $shardPath
                State = "MissingFile"
                DesiredContent = $expected
                Detail = "target rule shard does not exist"
            }
            continue
        }

        if ($existing.PSIsContainer -or ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            $rulePlans += [PSCustomObject]@{
                Name = "$Name[$partLabel/$($total.ToString('D2'))]"
                Client = $Client
                Mode = "antigravity_rules_dir"
                TargetPath = $shardPath
                State = "UnsafeTarget"
                DesiredContent = $null
                Detail = "target rule shard is a directory or reparse point"
            }
            continue
        }

        $content = [System.IO.File]::ReadAllText($shardPath)
        $newline = Get-PreferredNewline $content
        $block = New-ManagedRuleBlock -Name $Name -SourceContent $shards[$i] -Newline $newline
        $expected = (Get-AntigravityRuleHeader $Description $partNum $total $newline) + $block + $newline

        if ((Normalize-ManagedText $content) -ceq (Normalize-ManagedText $expected)) {
            $rulePlans += [PSCustomObject]@{
                Name = "$Name[$partLabel/$($total.ToString('D2'))]"
                Client = $Client
                Mode = "antigravity_rules_dir"
                TargetPath = $shardPath
                State = "Current"
                DesiredContent = $expected
                Detail = "generated Antigravity rule shard is current"
            }
            continue
        }

        $validMatches = @()
        $hasMalformed = $false
        $checkedNames = @()
        foreach ($markerName in $allAllowedMarkerNames) {
            if (-not $markerName -or ($checkedNames -contains $markerName)) { continue }
            $checkedNames += $markerName
            $candMarkers = Get-ManagedRuleMarkers $markerName
            $bMatches = @(Get-MarkerMatches -Content $content -Marker $candMarkers.Begin)
            $eMatches = @(Get-MarkerMatches -Content $content -Marker $candMarkers.End)
            if ($bMatches.Count -eq 0 -and $eMatches.Count -eq 0) {
                continue
            }
            if ($bMatches.Count -eq 1 -and $eMatches.Count -eq 1 -and $bMatches[0].Index -lt $eMatches[0].Index) {
                $validMatches += $markerName
            } else {
                $hasMalformed = $true
            }
        }

        if ($hasMalformed -or $validMatches.Count -gt 1) {
            $state = "Malformed"
            $detail = "managed markers in Antigravity rule shard are missing, duplicated, or out of order"
            $desiredOut = $null
        } elseif ($validMatches.Count -eq 1) {
            $state = if ($validMatches[0] -ceq $Name) { "Stale" } else { "Legacy" }
            $detail = "generated Antigravity rule shard differs from source"
            $desiredOut = $expected
        } else {
            $state = "UnmanagedFile"
            $detail = "dedicated Antigravity rule shard exists without managed markers"
            $desiredOut = $null
        }

        $rulePlans += [PSCustomObject]@{
            Name = "$Name[$partLabel/$($total.ToString('D2'))]"
            Client = $Client
            Mode = "antigravity_rules_dir"
            TargetPath = $shardPath
            State = $state
            DesiredContent = $desiredOut
            Detail = $detail
        }
    }

    if ($null -ne $dirItem) {
        $shardPattern = "^" + [regex]::Escape($FilePrefix) + "-[0-9]+\.md$"
        $dirChildren = @(Get-ChildItem -LiteralPath $TargetDir -Force | Sort-Object -Property Name)
        foreach ($child in $dirChildren) {
            if ($child.Name -notmatch $shardPattern) {
                continue
            }
            if ($desiredNamesLower.ContainsKey($child.Name.ToLowerInvariant())) {
                continue
            }
            $extraPlan = Get-LegacyManagedFilePlan `
                -Name $Name `
                -Client $Client `
                -Mode "antigravity_rules_dir" `
                -LegacyPath $child.FullName `
                -AllowedMarkerNames $allAllowedMarkerNames
            if ($null -ne $extraPlan) {
                $cleanupPlans += $extraPlan
            }
        }
    }

    return [PSCustomObject]@{
        RulePlans = $rulePlans
        CleanupPlans = $cleanupPlans
        ShardPaths = $shardPaths
    }
}

function Get-ReleasesRootFromSource {
    param([Parameter(Mandatory)][string]$SourceRoot)

    $normalized = Get-NormalizedPath $SourceRoot
    $leaf = Split-Path -Leaf $normalized
    $parent = Split-Path -Parent $normalized
    if (-not $parent) {
        return $null
    }
    $parentLeaf = Split-Path -Leaf $parent
    if ($parentLeaf -ieq "releases" -and $leaf -match "^[0-9a-fA-F]{7,40}(?:-[0-9a-fA-F]{8})?$") {
        return Get-NormalizedPath $parent
    }
    return $null
}

function Test-ManagedSourceRoot {
    param(
        [Parameter(Mandatory)][string]$EntryPath,
        [Parameter(Mandatory)][string]$SourceRoot,
        [AllowEmptyString()][string]$ReleasesRoot,
        [AllowEmptyCollection()][string[]]$NormalizedLegacyPaths
    )

    if (Test-SamePath $EntryPath $SourceRoot) {
        return $true
    }
    if ($ReleasesRoot) {
        $entryLeaf = Split-Path -Leaf $EntryPath
        $entryParent = Split-Path -Parent $EntryPath
        if ($entryParent -and (Test-SamePath $entryParent $ReleasesRoot) -and
            ($entryLeaf -match "^[0-9a-fA-F]{7,40}(?:-[0-9a-fA-F]{8})?$")) {
            return $true
        }
    }
    foreach ($legacyPath in @($NormalizedLegacyPaths)) {
        if ($legacyPath -and (Test-SamePath $EntryPath $legacyPath)) {
            return $true
        }
    }
    return $false
}

function Get-AntigravitySkillsJsonPlan {
    param(
        [Parameter(Mandatory)][string]$Client,
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$SourceRoot,
        [AllowEmptyCollection()][string[]]$SkillRelPaths,
        [AllowEmptyCollection()][string[]]$NormalizedLegacyPaths
    )

    $sourcePathForJson = (Get-NormalizedPath $SourceRoot).Replace("\", "/")
    $releasesRoot = Get-ReleasesRootFromSource $SourceRoot
    $desiredInclude = @($SkillRelPaths)
    $desiredEntry = [ordered]@{
        path = $sourcePathForJson
        include_only = $desiredInclude
    }

    $existing = Get-Item -LiteralPath $TargetPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        $doc = [ordered]@{
            entries = @($desiredEntry)
        }
        $desiredJson = (($doc | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "MissingFile"
            DesiredContent = $desiredJson
            Detail = "skills manifest does not exist"
        }
    }

    if ($existing.PSIsContainer -or
        ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "UnsafeTarget"
            DesiredContent = $null
            Detail = "target is a directory or reparse point"
        }
    }

    $rawText = [System.IO.File]::ReadAllText($TargetPath)
    try {
        $parsed = $rawText | ConvertFrom-Json
    } catch {
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "existing skills manifest is not valid JSON"
        }
    }
    if ($null -eq $parsed -or ($parsed -is [System.Array]) -or ($parsed -is [string]) -or ($parsed -is [ValueType])) {
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "Malformed"
            DesiredContent = $null
            Detail = "existing skills manifest root must be a JSON object"
        }
    }

    $targetDir = Split-Path -Parent $TargetPath
    $entriesProp = $parsed.PSObject.Properties["entries"]
    $existingEntries = @()
    if ($null -ne $entriesProp) {
        if ($null -eq $entriesProp.Value) {
            $existingEntries = @()
        } elseif ($entriesProp.Value -is [System.Array]) {
            $existingEntries = @($entriesProp.Value)
        } else {
            return [PSCustomObject]@{
                Client = $Client
                TargetPath = $TargetPath
                State = "Malformed"
                DesiredContent = $null
                Detail = "existing skills manifest 'entries' must be an array"
            }
        }
    }

    $matchIndices = @()
    $matchedPathChanged = $false
    for ($i = 0; $i -lt $existingEntries.Count; $i += 1) {
        $entryObj = $existingEntries[$i]
        if ($null -eq $entryObj) { continue }
        $entryPathVal = [string](Get-ObjectProperty $entryObj "path")
        if (-not $entryPathVal) { continue }
        try {
            $resolvedEntryPath = Expand-PortablePath -PathValue $entryPathVal -BasePath $targetDir
        } catch {
            continue
        }
        if (Test-ManagedSourceRoot `
            -EntryPath $resolvedEntryPath `
            -SourceRoot $SourceRoot `
            -ReleasesRoot $releasesRoot `
            -NormalizedLegacyPaths $NormalizedLegacyPaths) {
            $matchIndices += $i
            if (-not (Test-SamePath $resolvedEntryPath $SourceRoot)) {
                $matchedPathChanged = $true
            }
        }
    }

    if ($matchIndices.Count -gt 1) {
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "DuplicateRepoEntry"
            DesiredContent = $null
            Detail = "multiple entries reference the same source repository or its releases"
        }
    }

    $isCurrent = $false
    if ($matchIndices.Count -eq 1) {
        $currentEntry = $existingEntries[$matchIndices[0]]
        $currentIncludeProp = $currentEntry.PSObject.Properties["include_only"]
        $currentExcludeProp = $currentEntry.PSObject.Properties["exclude"]
        $currentPathVal = [string](Get-ObjectProperty $currentEntry "path")
        if ($currentPathVal -ceq $sourcePathForJson -and
            $null -ne $currentIncludeProp -and
            $null -eq $currentExcludeProp) {
            $currentInclude = @($currentIncludeProp.Value | ForEach-Object { [string]$_ })
            if ($currentInclude.Count -eq $desiredInclude.Count) {
                $allEqual = $true
                for ($j = 0; $j -lt $desiredInclude.Count; $j += 1) {
                    if ($currentInclude[$j] -cne $desiredInclude[$j]) {
                        $allEqual = $false
                        break
                    }
                }
                if ($allEqual) {
                    $isCurrent = $true
                }
            }
        }
    }

    if ($isCurrent) {
        return [PSCustomObject]@{
            Client = $Client
            TargetPath = $TargetPath
            State = "Current"
            DesiredContent = $null
            Detail = "skills manifest entry is current"
        }
    }

    $newEntries = @()
    if ($matchIndices.Count -eq 1) {
        for ($i = 0; $i -lt $existingEntries.Count; $i += 1) {
            if ($i -eq $matchIndices[0]) {
                $newEntries += $desiredEntry
            } else {
                $newEntries += $existingEntries[$i]
            }
        }
    } else {
        $newEntries = @($existingEntries) + @($desiredEntry)
    }

    $outDoc = [ordered]@{}
    $wroteEntries = $false
    foreach ($prop in $parsed.PSObject.Properties) {
        if ($prop.Name -eq "entries") {
            $outDoc["entries"] = @($newEntries)
            $wroteEntries = $true
        } else {
            $outDoc[$prop.Name] = $prop.Value
        }
    }
    if (-not $wroteEntries) {
        $outDoc["entries"] = @($newEntries)
    }
    $desiredJson = (($outDoc | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n"
    return [PSCustomObject]@{
        Client = $Client
        TargetPath = $TargetPath
        State = "Stale"
        DesiredContent = $desiredJson
        Detail = if ($matchIndices.Count -eq 0) {
            "skills manifest entry will be added"
        } elseif ($matchedPathChanged) {
            "skills manifest entry path will be updated to current source"
        } else {
            "skills manifest entry differs from declared skills"
        }
    }
}

function Write-Utf8FileAtomic {
    param(
        [Parameter(Mandatory)][string]$PathValue,
        [AllowEmptyString()][string]$Content
    )

    $parent = Split-Path -Parent $PathValue
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $tempName = "." + [System.IO.Path]::GetFileName($PathValue) + "." +
        [System.Guid]::NewGuid().ToString("N") + ".tmp"
    $tempPath = Join-Path $parent $tempName
    $backupPath = $tempPath + ".bak"
    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tempPath, $Content, $utf8)
        if (Test-Path -LiteralPath $PathValue -PathType Leaf) {
            [System.IO.File]::Replace($tempPath, $PathValue, $backupPath, $true)
        } else {
            [System.IO.File]::Move($tempPath, $PathValue)
        }
    } finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
        if (Test-Path -LiteralPath $backupPath) {
            Remove-Item -LiteralPath $backupPath -Force
        }
    }
}

$repoRoot = Get-NormalizedPath (Join-Path $PSScriptRoot "..")
for ($hop = 0; $hop -lt 5; $hop += 1) {
    $repoRootItem = Get-Item -LiteralPath $repoRoot -Force -ErrorAction SilentlyContinue
    if ($null -eq $repoRootItem) {
        break
    }
    $repoRootTarget = Get-LinkTarget $repoRootItem
    if (-not $repoRootTarget -or (Test-SamePath $repoRootTarget $repoRoot)) {
        break
    }
    $repoRoot = $repoRootTarget
}

if (-not $ManifestPath) {
    $ManifestPath = Join-Path $repoRoot "skills.manifest.json"
}

$explicitLocalConfig = $PSBoundParameters.ContainsKey("LocalConfigPath") -and $LocalConfigPath -and $LocalConfigPath.Trim()
$resolvedLocalConfigPath = $null
if ($explicitLocalConfig) {
    $candidateLocalConfig = Get-NormalizedPath (Expand-PortablePath -PathValue $LocalConfigPath.Trim() -BasePath $repoRoot)
    if (-not (Test-Path -LiteralPath $candidateLocalConfig -PathType Leaf)) {
        throw "Specified LocalConfigPath does not exist: $candidateLocalConfig"
    }
    $resolvedLocalConfigPath = $candidateLocalConfig
} else {
    $defaultRuntimeRoot = Get-NormalizedPath (Expand-PortablePath -PathValue "~/.claude/skills-runtime" -BasePath $repoRoot)
    $releasesRootFromRepo = Get-ReleasesRootFromSource $repoRoot
    if ($releasesRootFromRepo) {
        $inferredRuntimeRoot = Get-NormalizedPath (Split-Path -Parent $releasesRootFromRepo)
        $runtimeLocalConfig = Get-NormalizedPath (Join-Path $inferredRuntimeRoot "sync.local.json")
        if (Test-Path -LiteralPath $runtimeLocalConfig -PathType Leaf) {
            $resolvedLocalConfigPath = $runtimeLocalConfig
        }
    }
    if (-not $resolvedLocalConfigPath) {
        $repoLocalConfig = Get-NormalizedPath (Join-Path $repoRoot "sync.local.json")
        if (Test-Path -LiteralPath $repoLocalConfig -PathType Leaf) {
            $resolvedLocalConfigPath = $repoLocalConfig
        }
    }
    if (-not $resolvedLocalConfigPath) {
        $isForeignRuntimeRoot = $false
        if ($releasesRootFromRepo) {
            $inferredRuntimeRoot = Get-NormalizedPath (Split-Path -Parent $releasesRootFromRepo)
            if (-not (Test-SamePath $inferredRuntimeRoot $defaultRuntimeRoot)) {
                $isForeignRuntimeRoot = $true
            }
        }
        if (-not $isForeignRuntimeRoot) {
            $fallbackLocalConfig = Get-NormalizedPath (Join-Path $defaultRuntimeRoot "sync.local.json")
            if (Test-Path -LiteralPath $fallbackLocalConfig -PathType Leaf) {
                $resolvedLocalConfigPath = $fallbackLocalConfig
            }
        }
    }
}

if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    throw "Manifest not found: $ManifestPath"
}

$manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($manifest.version -ne 1) {
    throw "Unsupported manifest version: $($manifest.version)"
}
if (@($manifest.supported_platforms) -notcontains "windows") {
    throw "Manifest does not declare Windows support"
}
$platformName = "windows"

$localConfig = $null
if ($resolvedLocalConfigPath) {
    try {
        $localConfig = [System.IO.File]::ReadAllText($resolvedLocalConfigPath) | ConvertFrom-Json
    } catch {
        throw "Local config is not valid JSON: $resolvedLocalConfigPath ($($_.Exception.Message))"
    }
    if ($null -eq $localConfig -or ($localConfig -is [System.Array]) -or ($localConfig -is [string]) -or ($localConfig -is [ValueType])) {
        throw "Local config root must be a JSON object: $resolvedLocalConfigPath"
    }
}

$machineIdSource = [Environment]::MachineName
if ($localConfig) {
    $configuredMachineId = Get-ObjectProperty $localConfig "machine_id"
    if ($configuredMachineId) {
        $machineIdSource = [string]$configuredMachineId
    }
}
$machineId = Normalize-MachineId $machineIdSource

function Test-EntryPlatform {
    param(
        [Parameter(Mandatory)]
        [object]$Entry
    )

    $platforms = @(Get-ObjectProperty $Entry "platforms")
    if ($platforms.Count -eq 0) {
        throw "Entry must declare at least one platform: $($Entry.name)"
    }
    foreach ($platform in $platforms) {
        if (@($manifest.supported_platforms) -notcontains [string]$platform) {
            throw "Entry declares an unsupported platform: $($Entry.name) -> $platform"
        }
    }
    return $platforms -contains $platformName
}

function Test-LocalSkillEnabled {
    param(
        [Parameter(Mandatory)]
        [string]$SkillName
    )

    if (-not $localConfig) {
        return $true
    }
    $localSkills = Get-ObjectProperty $localConfig "skills"
    if (-not $localSkills) {
        return $true
    }
    $override = Get-ObjectProperty $localSkills $SkillName
    if (-not $override) {
        return $true
    }
    $enabled = Get-ObjectProperty $override "enabled"
    if ($null -eq $enabled) {
        return $true
    }
    return [bool]$enabled
}

$clientNames = @($manifest.clients.PSObject.Properties | ForEach-Object { $_.Name })
$localRules = @(if ($Scope -ne "Skills") { Get-LocalRules })
$selectableClients = $clientNames
if (@($localRules | Where-Object { $_.targets.client -contains "claude" }).Count) {
    $selectableClients += "claude"
}
if ($Client -and $Client.Count -gt 0) {
    $selectedClients = @($Client | ForEach-Object { $_ -split "," } | Where-Object { $_ })
} else {
    $selectedClients = @()
    foreach ($clientName in $selectableClients) {
        $definition = Get-ObjectProperty $manifest.clients $clientName
        $enabled = $clientName -eq "claude" -or [bool]$definition.enabled_by_default
        if ($localConfig) {
            $localClients = Get-ObjectProperty $localConfig "clients"
            if ($localClients) {
                $override = Get-ObjectProperty $localClients $clientName
                if ($override) {
                    $overrideEnabled = Get-ObjectProperty $override "enabled"
                    if ($null -ne $overrideEnabled) {
                        $enabled = [bool]$overrideEnabled
                    }
                }
            }
        }
        if ($enabled) {
            $selectedClients += $clientName
        }
    }
}

if ($selectedClients.Count -eq 0) {
    throw "No clients are enabled or selected"
}

foreach ($clientName in $selectedClients) {
    if ($selectableClients -notcontains $clientName) {
        throw "Client is not declared in the manifest: $clientName"
    }
}

$sourceRoot = Expand-PortablePath -PathValue ([string]$manifest.source_root) -BasePath $repoRoot
$normalizedLegacySourcePaths = @()
if ($LegacySourcePaths -and $LegacySourcePaths.Count -gt 0) {
    foreach ($rawLegacy in $LegacySourcePaths) {
        if (-not $rawLegacy -or -not $rawLegacy.Trim()) {
            continue
        }
        $expandedLegacy = Expand-PortablePath -PathValue $rawLegacy.Trim() -BasePath $repoRoot
        $normalizedLegacy = Get-NormalizedPath $expandedLegacy
        if ($normalizedLegacySourcePaths -notcontains $normalizedLegacy) {
            $normalizedLegacySourcePaths += $normalizedLegacy
        }
    }
}
$manageSkills = $Scope -in @("All", "Skills")
$retiredSkills = @(Get-ObjectProperty $manifest "retired_skills" | Where-Object { $null -ne $_ })
foreach ($name in $retiredSkills) {
    if ($name -cnotmatch '^[a-z0-9][a-z0-9-]{0,63}$') {
        throw "Invalid retired skill name: $name"
    }
}
$manageRules = $Scope -in @("All", "Rules")
$declaredEntries = @()
$seenNames = @{}
$canonicalSkillNames = @{}

foreach ($skill in @($manifest.skills)) {
    $name = [string]$skill.name
    if ($name -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
        throw "Invalid skill name: $name"
    }
    if ($seenNames.ContainsKey($name)) {
        throw "Duplicate skill or alias name: $name"
    }
    $seenNames[$name] = $true
    $canonicalSkillNames[$name] = $true

    $sourcePath = Expand-PortablePath -PathValue ([string]$skill.source) -BasePath $sourceRoot
    if (-not (Test-Path -LiteralPath (Join-Path $sourcePath "SKILL.md") -PathType Leaf)) {
        throw "Skill is missing SKILL.md: $name ($sourcePath)"
    }
    if ((Test-EntryPlatform $skill) -and (Test-LocalSkillEnabled $name)) {
        $declaredEntries += [PSCustomObject]@{
            Name = $name
            SourceRelPath = ([string]$skill.source).Replace("\", "/")
            SourcePath = $sourcePath
            Targets = @($skill.targets)
            Kind = "skill"
            InsideSourceRoot = $true
        }
    }
}

foreach ($alias in @($manifest.aliases)) {
    $name = [string]$alias.name
    if ($name -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
        throw "Invalid alias name: $name"
    }
    if ($seenNames.ContainsKey($name)) {
        throw "Duplicate skill or alias name: $name"
    }
    $seenNames[$name] = $true
    $canonicalName = [string](Get-ObjectProperty $alias "canonical")
    if (-not $canonicalName) {
        throw "Alias must declare canonical: $name"
    }
    if (-not $canonicalSkillNames.ContainsKey($canonicalName)) {
        throw "Alias canonical skill is not declared: $name -> $canonicalName"
    }

    $sourcePath = Expand-PortablePath -PathValue ([string]$alias.source) -BasePath $sourceRoot
    if (-not (Test-Path -LiteralPath (Join-Path $sourcePath "SKILL.md") -PathType Leaf)) {
        throw "Alias source is missing SKILL.md: $name ($sourcePath)"
    }
    if ((Test-EntryPlatform $alias) -and (Test-LocalSkillEnabled $canonicalName)) {
        $declaredEntries += [PSCustomObject]@{
            Name = $name
            SourceRelPath = ([string]$alias.source).Replace("\", "/")
            SourcePath = $sourcePath
            Targets = @($alias.targets)
            Kind = "alias"
            InsideSourceRoot = $true
        }
    }
}

$snapshotLocalSkills = @{}
$deployMetaPath = Join-Path $sourceRoot ".deploy-meta.json"
if (Test-Path -LiteralPath $deployMetaPath -PathType Leaf) {
    try {
        $deployMeta = [System.IO.File]::ReadAllText($deployMetaPath) | ConvertFrom-Json
    } catch {
        throw "Snapshot .deploy-meta.json is malformed: $deployMetaPath"
    }
    $metaLocalSkills = Get-ObjectProperty $deployMeta "localSkills"
    if ($null -ne $metaLocalSkills) {
        foreach ($metaSkillName in @($metaLocalSkills)) {
            if ($null -ne $metaSkillName -and [string]$metaSkillName) {
                $snapshotLocalSkills[[string]$metaSkillName] = $true
            }
        }
    }
}

if ($localConfig) {
    $localSkillsProp = $localConfig.PSObject.Properties["local_skills"]
    if ($null -ne $localSkillsProp -and $null -ne $localSkillsProp.Value) {
        if (-not ($localSkillsProp.Value -is [System.Array])) {
            throw "local_skills in $resolvedLocalConfigPath must be a JSON array"
        }
        $localConfigDir = Split-Path -Parent $resolvedLocalConfigPath
        $normalizedSourceRootForLocal = Get-NormalizedPath $sourceRoot
        $sourceRootPrefixForLocal = $normalizedSourceRootForLocal + [System.IO.Path]::DirectorySeparatorChar
        $orderedLocalEntries = New-Object "System.Collections.Generic.SortedDictionary[string, object]" ([System.StringComparer]::Ordinal)

        foreach ($localEntry in $localSkillsProp.Value) {
            if ($null -eq $localEntry -or ($localEntry -is [System.Array]) -or ($localEntry -is [string]) -or ($localEntry -is [ValueType])) {
                throw "Each item in local_skills must be a JSON object"
            }
            $name = [string](Get-ObjectProperty $localEntry "name")
            if ($name -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
                throw "Invalid local skill name: $name"
            }
            if ($seenNames.ContainsKey($name)) {
                throw "Duplicate local skill name or conflict with public manifest: $name"
            }
            $seenNames[$name] = $true
            $canonicalSkillNames[$name] = $true

            $rawSource = [string](Get-ObjectProperty $localEntry "source")
            if (-not $rawSource -or -not $rawSource.Trim()) {
                throw "Local skill must declare a non-empty source: $name"
            }

            $platformsProp = $localEntry.PSObject.Properties["platforms"]
            if ($null -eq $platformsProp -or $null -eq $platformsProp.Value) {
                $entryPlatforms = @("windows", "linux")
            } else {
                if (-not ($platformsProp.Value -is [System.Array]) -or $platformsProp.Value.Count -eq 0) {
                    throw "Local skill platforms must be a non-empty array: $name"
                }
                $entryPlatforms = @($platformsProp.Value | ForEach-Object { [string]$_ })
            }
            foreach ($p in $entryPlatforms) {
                if (@($manifest.supported_platforms) -notcontains $p) {
                    throw "Local skill declares an unsupported platform: $name -> $p"
                }
            }

            $targetsProp = $localEntry.PSObject.Properties["targets"]
            if ($null -eq $targetsProp -or $null -eq $targetsProp.Value) {
                $entryTargets = @("cursor", "codex", "antigravity")
            } else {
                if (-not ($targetsProp.Value -is [System.Array])) {
                    throw "Local skill targets must be an array: $name"
                }
                $entryTargets = @($targetsProp.Value | ForEach-Object { [string]$_ })
            }
            foreach ($t in $entryTargets) {
                if ($clientNames -notcontains $t) {
                    throw "Local skill declares an undeclared target client: $name -> $t"
                }
            }

            $enabledProp = $localEntry.PSObject.Properties["enabled"]
            if ($null -eq $enabledProp -or $null -eq $enabledProp.Value) {
                $entryEnabled = $true
            } elseif ($enabledProp.Value -is [bool]) {
                $entryEnabled = [bool]$enabledProp.Value
            } else {
                throw "Local skill enabled must be a boolean: $name"
            }

            if (($entryPlatforms -contains $platformName) -and $entryEnabled -and (Test-LocalSkillEnabled $name)) {
                $snapshotSkillDir = Get-NormalizedPath (Join-Path $sourceRoot $name)
                if ($snapshotLocalSkills.ContainsKey($name) -and
                    (Test-Path -LiteralPath (Join-Path $snapshotSkillDir "SKILL.md") -PathType Leaf)) {
                    $effectiveSourcePath = $snapshotSkillDir
                    $effectiveRelPath = $name
                    $insideSourceRoot = $true
                } else {
                    $expandedLocalSource = Get-NormalizedPath (Expand-PortablePath -PathValue $rawSource.Trim() -BasePath $localConfigDir)
                    if (-not (Test-Path -LiteralPath $expandedLocalSource -PathType Container)) {
                        throw "Local skill source directory not found: $name ($expandedLocalSource)"
                    }
                    if (-not (Test-Path -LiteralPath (Join-Path $expandedLocalSource "SKILL.md") -PathType Leaf)) {
                        throw "Local skill is missing SKILL.md: $name ($expandedLocalSource)"
                    }
                    $effectiveSourcePath = $expandedLocalSource
                    if ($effectiveSourcePath.StartsWith($sourceRootPrefixForLocal, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $effectiveRelPath = $effectiveSourcePath.Substring($sourceRootPrefixForLocal.Length).Replace("\", "/")
                        $insideSourceRoot = $true
                    } else {
                        $effectiveRelPath = $null
                        $insideSourceRoot = $false
                    }
                }

                $orderedLocalEntries[$name] = [PSCustomObject]@{
                    Name = $name
                    SourceRelPath = $effectiveRelPath
                    SourcePath = $effectiveSourcePath
                    Targets = $entryTargets
                    Kind = "local_skill"
                    InsideSourceRoot = $insideSourceRoot
                }
            }
        }

        foreach ($entry in $orderedLocalEntries.Values) {
            $declaredEntries += $entry
        }
    }
}

if ($localConfig) {
    $localSkills = Get-ObjectProperty $localConfig "skills"
    if ($localSkills) {
        foreach ($localSkillName in @($localSkills.PSObject.Properties | ForEach-Object { $_.Name })) {
            if (-not $canonicalSkillNames.ContainsKey($localSkillName) -and $retiredSkills -notcontains $localSkillName) {
                throw "Local config references an undeclared skill: $localSkillName"
            }
        }
    }
}

$operations = @()
$retirementCandidates = @()
$releasesRoot = Get-ReleasesRootFromSource $sourceRoot
$skillManifestPlans = @()
$antigravityExternalNotes = @()
if ($manageSkills) {
foreach ($clientName in $selectedClients) {
    if ($clientName -eq "claude") { continue }
    $definition = Get-ObjectProperty $manifest.clients $clientName
    $rootValue = [string]$definition.root
    $linkType = [string](Get-ObjectProperty $definition "windows_link_type")
    if (-not $linkType) {
        $linkType = "junction"
    }

    if ($localConfig) {
        $localClients = Get-ObjectProperty $localConfig "clients"
        if ($localClients) {
            $override = Get-ObjectProperty $localClients $clientName
            if ($override) {
                $overrideRoot = Get-ObjectProperty $override "root"
                if ($overrideRoot) {
                    $rootValue = [string]$overrideRoot
                }
            }
        }
    }

    $clientRoot = Expand-PortablePath -PathValue $rootValue -BasePath $repoRoot
    Assert-SafeClientRoot -ClientRoot $clientRoot -SourceRoot $sourceRoot

    if ($linkType -eq "antigravity_skills_json") {
        $clientSkillRelPaths = @()
        foreach ($entry in $declaredEntries) {
            if ($entry.Targets -notcontains $clientName) {
                continue
            }
            if (-not $entry.InsideSourceRoot -or -not $entry.SourceRelPath) {
                $antigravityExternalNotes += "[$clientName] skipped external local_skill '$($entry.Name)' outside source_root ($($entry.SourcePath)); deploy via deploy_skills.ps1 to include it in the read-only snapshot"
                continue
            }
            if ($clientSkillRelPaths -notcontains $entry.SourceRelPath) {
                $clientSkillRelPaths += $entry.SourceRelPath
            }
        }
        $skillManifestPlans += Get-AntigravitySkillsJsonPlan `
            -Client $clientName `
            -TargetPath $clientRoot `
            -SourceRoot $sourceRoot `
            -SkillRelPaths $clientSkillRelPaths `
            -NormalizedLegacyPaths $normalizedLegacySourcePaths
        continue
    }

    if ($linkType -ne "junction") {
        throw "Unsupported windows_link_type for client ${clientName}: $linkType"
    }

    foreach ($name in $retiredSkills) {
        $retirementCandidates += Join-Path $clientRoot $name
    }

    foreach ($entry in $declaredEntries) {
        if ($entry.Targets -notcontains $clientName) {
            continue
        }
        $operations += [PSCustomObject]@{
            Client = $clientName
            ClientRoot = $clientRoot
            Name = $entry.Name
            SourcePath = $entry.SourcePath
            TargetPath = Join-Path $clientRoot $entry.Name
            Kind = $entry.Kind
        }
    }
}
}

$managedRulePlans = @()
$legacyCleanupPlans = @()
if ($manageRules) {
    $managedRuleTargetPaths = @{}
    $managedRules = Get-ObjectProperty $manifest "managed_rules"
    $blocks = @{}
    $ownedNames = @{}
    foreach ($public in @($managedRules)) {
        if ($null -eq $public) { continue }
        $ownedNames[$public.name] = $true
        foreach ($old in @(Get-ObjectProperty $public "legacy_names")) { if ($old) { $ownedNames[$old] = $true } }
    }
    foreach ($rule in (@($managedRules) + $localRules)) {
        if ($null -eq $rule) {
            continue
        }
        $ruleName = [string]$rule.name
        if ($ruleName -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
            throw "Invalid managed rule name: $ruleName"
        }
        $ruleLegacyNames = @()
        $legacyNamesProp = $rule.PSObject.Properties["legacy_names"]
        if ($null -ne $legacyNamesProp -and $null -ne $legacyNamesProp.Value) {
            if (-not ($legacyNamesProp.Value -is [System.Array])) {
                throw "Managed rule legacy_names must be an array: $ruleName"
            }
            foreach ($ln in $legacyNamesProp.Value) {
                $lnStr = [string]$ln
                if ($lnStr -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
                    throw "Invalid managed rule legacy_name: $ruleName -> $lnStr"
                }
                if ($lnStr -ceq $ruleName) {
                    throw "Managed rule legacy_name must differ from current name: $ruleName"
                }
                if ($ruleLegacyNames -notcontains $lnStr) {
                    $ruleLegacyNames += $lnStr
                }
            }
        }
        if (-not (Test-EntryPlatform $rule)) {
            continue
        }

        $private = $localRules -contains $rule
        if ($private) {
            if ($ownedNames.ContainsKey($ruleName)) { throw "Local rule collides with a public rule: $ruleName" }
            if (-not @($rule.targets | Where-Object { $selectedClients -contains $_.client }).Count) { continue }
            $description = "Local rules generated by claude_skills ($ruleName)"
            $ruleSourcePath = Expand-PortablePath $rule.source (Split-Path -Parent $resolvedLocalConfigPath)
        } else {
            $description = "Global rules generated from claude_skills/" + ([string]$rule.source).Replace("\", "/")
            $ruleSourcePath = Expand-PortablePath $rule.source $sourceRoot
        }
        $normalizedSourceRoot = Get-NormalizedPath $sourceRoot
        $sourcePrefix = $normalizedSourceRoot + [System.IO.Path]::DirectorySeparatorChar
        $normalizedRuleSource = Get-NormalizedPath $ruleSourcePath
        $inside = (Test-SamePath $normalizedRuleSource $normalizedSourceRoot) -or
            $normalizedRuleSource.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)
        if ($private -and $inside) { throw "Local rule source must be outside the repository: $ruleName" }
        if (-not $private -and -not $inside) {
            throw "Managed rule source escapes repository: $ruleName -> $ruleSourcePath"
        }
        if (-not (Test-Path -LiteralPath $ruleSourcePath -PathType Leaf)) {
            throw "Managed rule source not found: $ruleName ($ruleSourcePath)"
        }
        $ruleSourceContent = [System.IO.File]::ReadAllText($ruleSourcePath)
        if ($private -and (-not $ruleSourceContent.Trim() -or $ruleSourceContent.Contains([char]0) -or $ruleSourceContent -match '<!-- (BEGIN|END) claude_skills:')) {
            throw "Empty local rule or reserved managed markers: $ruleName"
        }

        foreach ($target in @($rule.targets)) {
            $targetClient = [string]$target.client
            if ($selectableClients -notcontains $targetClient) {
                throw "Managed rule target client is not declared: $ruleName -> $targetClient"
            }
            if ($selectedClients -notcontains $targetClient) {
                continue
            }
            $mode = [string]$target.mode
            if ($mode -notin @("managed_block", "cursor_mdc", "antigravity_rules_dir")) {
                throw "Unsupported managed rule mode: $ruleName -> $mode"
            }
            $targetPath = Expand-PortablePath -PathValue ([string]$target.path) -BasePath $repoRoot
            $normalizedTarget = Get-NormalizedPath $targetPath
            if ((Test-SamePath $normalizedTarget $normalizedSourceRoot) -or
                $normalizedTarget.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing to manage a rule target inside the source repository: $targetPath"
            }

            if ($private -and (Test-SamePath $normalizedTarget $ruleSourcePath)) {
                throw "Local rule source is also a target: $targetPath"
            }
            $targetProtectedNormalizedPaths = @($normalizedTarget)
            if ($mode -eq "antigravity_rules_dir") {
                $filePrefix = [string](Get-ObjectProperty $target "file_prefix")
                if (-not $filePrefix -or -not $filePrefix.Trim()) {
                    $filePrefix = "claude-skills-$ruleName"
                } else {
                    $filePrefix = $filePrefix.Trim()
                }
                $maxShardBytesProp = $target.PSObject.Properties["max_shard_bytes"]
                $maxShardBytes = 18000
                if ($null -ne $maxShardBytesProp -and $null -ne $maxShardBytesProp.Value) {
                    $maxShardBytes = [int]$maxShardBytesProp.Value
                }
                $dirPrefixKey = "${normalizedTarget}::$($filePrefix.ToLowerInvariant())"
                if ($managedRuleTargetPaths.ContainsKey($dirPrefixKey)) {
                    throw "Duplicate Antigravity rules dir + file_prefix target: $targetPath ($filePrefix)"
                }
                $managedRuleTargetPaths[$dirPrefixKey] = $true

                $agyDirPlans = Get-AntigravityRulesDirPlans `
                    -Name $ruleName `
                    -Client $targetClient `
                    -TargetDir $targetPath `
                    -FilePrefix $filePrefix `
                    -SourceContent $ruleSourceContent `
                    -Description $description `
                    -MaxShardBytes $maxShardBytes -LocalRule:$private `
                    -LegacyNames $ruleLegacyNames

                foreach ($sp in @($agyDirPlans.ShardPaths)) {
                    $normSp = Get-NormalizedPath $sp
                    if ($managedRuleTargetPaths.ContainsKey($normSp)) {
                        throw "Duplicate managed rule target path: $sp"
                    }
                    $managedRuleTargetPaths[$normSp] = $true
                    $targetProtectedNormalizedPaths += $normSp
                }
                $managedRulePlans += @($agyDirPlans.RulePlans)
                $legacyCleanupPlans += @($agyDirPlans.CleanupPlans)
            } else {
                $previous = $blocks[$normalizedTarget]
                if ($managedRuleTargetPaths.ContainsKey($normalizedTarget) -and
                    -not ($private -and $mode -eq "managed_block" -and $previous -and $previous.Client -eq $targetClient)) {
                    throw "Duplicate managed rule target path: $targetPath"
                }
                if ($previous -and $null -eq $previous.DesiredContent) { continue }
                $planned = if ($previous) { $previous.DesiredContent } else { $null }
                $managedRuleTargetPaths[$normalizedTarget] = $true
                $legacyExactContent = [string](Get-ObjectProperty $target "legacy_exact_content")
                $plan = Get-ManagedRulePlan -PlannedContent $planned `
                    -Name $ruleName `
                    -Client $targetClient `
                    -Mode $mode `
                    -TargetPath $targetPath `
                    -SourceContent $ruleSourceContent `
                    -Description $description `
                    -LegacyExactContent $legacyExactContent `
                    -LegacyNames $ruleLegacyNames
                if ($previous) {
                    # Fold independent blocks into one atomic file replacement, including first creation.
                    $previous.Name += " + $ruleName"
                    if ($plan.State -ne "Current") {
                        $previous.DesiredContent = $plan.DesiredContent
                        $previous.State = $plan.State
                        $previous.Detail = $plan.Detail
                    }
                } else {
                    if ($mode -eq "managed_block") { $blocks[$normalizedTarget] = $plan }
                    $managedRulePlans += $plan
                }
            }

            $legacyPathsProp = $target.PSObject.Properties["legacy_paths"]
            if ($null -ne $legacyPathsProp -and $null -ne $legacyPathsProp.Value) {
                if (-not ($legacyPathsProp.Value -is [System.Array])) {
                    throw "Managed rule target legacy_paths must be an array: $ruleName -> $targetClient"
                }
                $seenLegacyPaths = @{}
                foreach ($rawLegacyPath in $legacyPathsProp.Value) {
                    $lpStr = [string]$rawLegacyPath
                    if (-not $lpStr -or -not $lpStr.Trim()) {
                        throw "Managed rule target legacy_paths contains empty path: $ruleName -> $targetClient"
                    }
                    $expandedLegacyPath = Expand-PortablePath -PathValue $lpStr.Trim() -BasePath $repoRoot
                    $normalizedLegacyPath = Get-NormalizedPath $expandedLegacyPath
                    if ((Test-SamePath $normalizedLegacyPath $normalizedSourceRoot) -or
                        $normalizedLegacyPath.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                        throw "Refusing to inspect legacy rule path inside the source repository: $expandedLegacyPath"
                    }
                    foreach ($protPath in $targetProtectedNormalizedPaths) {
                        if (Test-SamePath $normalizedLegacyPath $protPath) {
                            throw "Legacy rule path must differ from target path: $expandedLegacyPath"
                        }
                    }
                    if ($seenLegacyPaths.ContainsKey($normalizedLegacyPath)) {
                        continue
                    }
                    $seenLegacyPaths[$normalizedLegacyPath] = $true
                    $cleanupPlan = Get-LegacyManagedFilePlan `
                        -Name $ruleName `
                        -Client $targetClient `
                        -Mode $mode `
                        -LegacyPath $expandedLegacyPath `
                        -AllowedMarkerNames (@($ruleName) + @($ruleLegacyNames))
                    if ($null -ne $cleanupPlan) {
                        $legacyCleanupPlans += $cleanupPlan
                    }
                }
            }

            $legacyBlockPathsProp = $target.PSObject.Properties["legacy_block_paths"]
            if ($null -ne $legacyBlockPathsProp -and $null -ne $legacyBlockPathsProp.Value) {
                if (-not ($legacyBlockPathsProp.Value -is [System.Array])) {
                    throw "Managed rule target legacy_block_paths must be an array: $ruleName -> $targetClient"
                }
                $seenLegacyBlockPaths = @{}
                foreach ($rawLegacyBlockPath in $legacyBlockPathsProp.Value) {
                    $lbStr = [string]$rawLegacyBlockPath
                    if (-not $lbStr -or -not $lbStr.Trim()) {
                        throw "Managed rule target legacy_block_paths contains empty path: $ruleName -> $targetClient"
                    }
                    $expandedLegacyBlockPath = Expand-PortablePath -PathValue $lbStr.Trim() -BasePath $repoRoot
                    $normalizedLegacyBlockPath = Get-NormalizedPath $expandedLegacyBlockPath
                    if ((Test-SamePath $normalizedLegacyBlockPath $normalizedSourceRoot) -or
                        $normalizedLegacyBlockPath.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                        throw "Refusing to inspect legacy block rule path inside the source repository: $expandedLegacyBlockPath"
                    }
                    foreach ($protPath in $targetProtectedNormalizedPaths) {
                        if (Test-SamePath $normalizedLegacyBlockPath $protPath) {
                            throw "Legacy block rule path must differ from target path: $expandedLegacyBlockPath"
                        }
                    }
                    if ($seenLegacyBlockPaths.ContainsKey($normalizedLegacyBlockPath)) {
                        continue
                    }
                    $seenLegacyBlockPaths[$normalizedLegacyBlockPath] = $true
                    $stripPlan = Get-LegacyBlockStripPlan `
                        -Name $ruleName `
                        -Client $targetClient `
                        -Mode $mode `
                        -LegacyPath $expandedLegacyBlockPath `
                        -AllowedMarkerNames (@($ruleName) + @($ruleLegacyNames))
                    if ($null -ne $stripPlan) {
                        $legacyCleanupPlans += $stripPlan
                    }
                }
            }
        }
    }
}

Write-Host "machine_id: $machineId"
Write-Host "platform: $platformName"
Write-Host "command: $Command"
Write-Host "scope: $Scope"
Write-Host "clients: $($selectedClients -join ', ')"
Write-Host "manifest: $ManifestPath"
if ($localConfig) {
    Write-Host "local override: $resolvedLocalConfigPath"
} else {
    Write-Host "local override: not configured (using hostname and manifest defaults)"
}
Write-Host "---"

$ruleChanges = 0
$ruleOk = 0
$ruleConflicts = 0
$ruleMissingOrStale = 0
$ruleIndex = 0
$ruleConflictStates = @("UnmanagedFile", "Malformed", "UnsafeTarget")
$allRulePlans = @($managedRulePlans) + @($legacyCleanupPlans)
$blockRuleWrites = $Command -eq "Sync" -and -not $DryRun -and
    @($allRulePlans | Where-Object { $_.State -in $ruleConflictStates }).Count -gt 0

foreach ($plan in $managedRulePlans) {
    $ruleIndex += 1
    $prefix = "[$ruleIndex/$($managedRulePlans.Count)] [rule:$($plan.Client)] $($plan.Name)"
    switch ($plan.State) {
        "Current" {
            Write-Host "$prefix OK -> $($plan.TargetPath)"
            $ruleOk += 1
        }
        { $_ -in @("MissingFile", "Unmanaged", "Legacy", "Stale") } {
            if ($Command -eq "Doctor") {
                Write-Host "$prefix $($plan.State.ToUpperInvariant()): $($plan.Detail)" -ForegroundColor Yellow
                $ruleMissingOrStale += 1
            } elseif ($DryRun) {
                Write-Host "$prefix would create/update -> $($plan.TargetPath)"
                $ruleChanges += 1
            } elseif ($blockRuleWrites) {
                Write-Host "$prefix not updated because managed-rule preflight found a conflict" -ForegroundColor Yellow
            } else {
                Write-Utf8FileAtomic -PathValue $plan.TargetPath -Content $plan.DesiredContent
                Write-Host "$prefix created/updated -> $($plan.TargetPath)" -ForegroundColor Green
                $ruleChanges += 1
            }
        }
        default {
            Write-Host "$prefix CONFLICT: $($plan.Detail) -> $($plan.TargetPath)" -ForegroundColor Red
            $ruleConflicts += 1
        }
    }
}

$cleanupIndex = 0
foreach ($cleanup in $legacyCleanupPlans) {
    $cleanupIndex += 1
    $prefix = "[legacy $cleanupIndex/$($legacyCleanupPlans.Count)] [rule:$($cleanup.Client)] $($cleanup.Name)"
    switch ($cleanup.State) {
        "LegacyCleanup" {
            if ($Command -eq "Doctor") {
                Write-Host "$prefix LEGACYCLEANUP: $($cleanup.Detail) -> $($cleanup.TargetPath)" -ForegroundColor Yellow
                $ruleMissingOrStale += 1
            } elseif ($DryRun) {
                Write-Host "$prefix would remove legacy managed file -> $($cleanup.TargetPath)"
                $ruleChanges += 1
            } elseif ($blockRuleWrites) {
                Write-Host "$prefix not removed because managed-rule preflight found a conflict -> $($cleanup.TargetPath)" -ForegroundColor Yellow
            } else {
                [System.IO.File]::Delete($cleanup.TargetPath)
                Write-Host "$prefix removed legacy managed file -> $($cleanup.TargetPath)" -ForegroundColor Green
                $ruleChanges += 1
            }
        }
        "LegacyBlockStrip" {
            if ($Command -eq "Doctor") {
                Write-Host "$prefix LEGACYBLOCKSTRIP: $($cleanup.Detail) -> $($cleanup.TargetPath)" -ForegroundColor Yellow
                $ruleMissingOrStale += 1
            } elseif ($DryRun) {
                Write-Host "$prefix would strip legacy managed block (preserving local content) -> $($cleanup.TargetPath)"
                $ruleChanges += 1
            } elseif ($blockRuleWrites) {
                Write-Host "$prefix not updated because managed-rule preflight found a conflict -> $($cleanup.TargetPath)" -ForegroundColor Yellow
            } else {
                Write-Utf8FileAtomic -PathValue $cleanup.TargetPath -Content $cleanup.DesiredContent
                Write-Host "$prefix stripped legacy managed block (preserved local content) -> $($cleanup.TargetPath)" -ForegroundColor Green
                $ruleChanges += 1
            }
        }
        "LegacyUnmanagedSkipped" {
            Write-Host "$prefix SKIP: $($cleanup.Detail) -> $($cleanup.TargetPath)" -ForegroundColor Yellow
        }
        default {
            Write-Host "$prefix CONFLICT: $($cleanup.Detail) -> $($cleanup.TargetPath)" -ForegroundColor Red
            $ruleConflicts += 1
        }
    }
}

if ($Command -eq "Sync" -and $ruleConflicts -gt 0) {
    Write-Host "---"
    Write-Host "Skills: not processed because managed-rule preflight failed"
    Write-Host "Rules: OK $ruleOk, create/update $ruleChanges, missing/stale $ruleMissingOrStale, conflicts $ruleConflicts"
    exit 1
}

$created = 0
$ok = 0
$conflicts = 0
$missing = 0
$index = 0

foreach ($targetPath in $retirementCandidates) {
    $existing = Get-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing) { continue }
    $linkTarget = Get-LinkTarget $existing
    if (-not $linkTarget -or (Split-Path -Leaf $linkTarget) -ine (Split-Path -Leaf $targetPath)) { continue }
    if (-not (Test-ManagedSourceRoot -EntryPath (Split-Path -Parent $linkTarget) -SourceRoot $sourceRoot `
        -ReleasesRoot $releasesRoot -NormalizedLegacyPaths $normalizedLegacySourcePaths)) { continue }

    if ($Command -eq "Doctor") {
        Write-Host "Retired skill link remains: $targetPath"
        $missing += 1
    } elseif ($DryRun) {
        Write-Host "Would remove retired skill link: $targetPath"
    } else {
        Remove-ExistingLink $targetPath
        Write-Host "Removed retired skill link: $targetPath"
    }
}

foreach ($operation in $operations) {
    $index += 1
    $prefix = "[$index/$($operations.Count)] [$($operation.Client)] $($operation.Name)"
    $existing = Get-Item -LiteralPath $operation.TargetPath -Force -ErrorAction SilentlyContinue

    if ($null -eq $existing) {
        if ($Command -eq "Doctor") {
            Write-Host "$prefix MISSING -> $($operation.SourcePath)" -ForegroundColor Yellow
            $missing += 1
            continue
        }
        if ($DryRun) {
            Write-Host "$prefix would create junction -> $($operation.SourcePath)"
            $created += 1
            continue
        }
        if (-not (Test-Path -LiteralPath $operation.ClientRoot -PathType Container)) {
            New-Item -ItemType Directory -Path $operation.ClientRoot -Force | Out-Null
        }
        New-Item -ItemType Junction -Path $operation.TargetPath -Target $operation.SourcePath | Out-Null
        Write-Host "$prefix created junction -> $($operation.SourcePath)" -ForegroundColor Green
        $created += 1
        continue
    }

    $linkTarget = Get-LinkTarget $existing
    if ($linkTarget -and (Test-SamePath $linkTarget $operation.SourcePath)) {
        Write-Host "$prefix OK -> $linkTarget"
        $ok += 1
        continue
    }

    if ($linkTarget) {
        if ($Command -eq "Sync" -and $RepairLinks) {
            if ($DryRun) {
                Write-Host "$prefix would repair junction: $linkTarget -> $($operation.SourcePath)" -ForegroundColor Yellow
            } else {
                Remove-ExistingLink $operation.TargetPath
                New-Item -ItemType Junction -Path $operation.TargetPath -Target $operation.SourcePath | Out-Null
                Write-Host "$prefix repaired junction -> $($operation.SourcePath)" -ForegroundColor Green
            }
            $created += 1
            continue
        }
        Write-Host "$prefix CONFLICT: existing link points to $linkTarget; use -RepairLinks to replace the link" -ForegroundColor Red
        $conflicts += 1
        continue
    }

    Write-Host "$prefix CONFLICT: target is a regular file or real directory; it will not be overwritten" -ForegroundColor Red
    $conflicts += 1
}

foreach ($note in $antigravityExternalNotes) {
    Write-Host $note -ForegroundColor Yellow
}

$manifestIndex = 0
foreach ($manifestPlan in $skillManifestPlans) {
    $manifestIndex += 1
    $prefix = "[$manifestIndex/$($skillManifestPlans.Count)] [$($manifestPlan.Client)] skills.json"
    switch ($manifestPlan.State) {
        "Current" {
            Write-Host "$prefix OK -> $($manifestPlan.TargetPath)"
            $ok += 1
        }
        { $_ -in @("MissingFile", "Stale") } {
            if ($Command -eq "Doctor") {
                Write-Host "$prefix $($manifestPlan.State.ToUpperInvariant()): $($manifestPlan.Detail) -> $($manifestPlan.TargetPath)" -ForegroundColor Yellow
                $missing += 1
            } elseif ($DryRun) {
                Write-Host "$prefix would create/update -> $($manifestPlan.TargetPath)"
                $created += 1
            } else {
                Write-Utf8FileAtomic -PathValue $manifestPlan.TargetPath -Content $manifestPlan.DesiredContent
                Write-Host "$prefix created/updated -> $($manifestPlan.TargetPath)" -ForegroundColor Green
                $created += 1
            }
        }
        default {
            Write-Host "$prefix CONFLICT: $($manifestPlan.Detail) -> $($manifestPlan.TargetPath)" -ForegroundColor Red
            $conflicts += 1
        }
    }
}

Write-Host "---"
Write-Host "Skills: OK $ok, create/repair $created, missing $missing, conflicts $conflicts"
Write-Host "Rules: OK $ruleOk, create/update $ruleChanges, missing/stale $ruleMissingOrStale, conflicts $ruleConflicts"

if ($Command -eq "Doctor") {
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if (-not $gitCmd) {
        Write-Host "Git transport: SKIP (git executable not found in PATH)"
    } else {
        $extraHeaders = @()
        foreach ($gitKey in @("http.extraHeader", "http.https://github.com/.extraHeader")) {
            $prevErr = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                $gitOut = & git config --global --get-all $gitKey 2>$null
                $gitRc = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevErr
            }
            if ($gitRc -eq 0 -and $gitOut) {
                $extraHeaders += @($gitOut | ForEach-Object { [string]$_ })
            }
        }
        $hasConnClose = $false
        foreach ($hdr in $extraHeaders) {
            if ($hdr -match "(?i)(^|;\s*)Connection\s*:\s*close(\s*;|$)") {
                $hasConnClose = $true
                break
            }
        }
        if ($hasConnClose) {
            Write-Host "Git transport: OK (http.extraHeader includes 'Connection: close')"
        } else {
            Write-Host "Git transport: NOTE - git global http.extraHeader lacks 'Connection: close' (recommended on proxy-chain machines: git config --global http.extraHeader `"Connection: close`")" -ForegroundColor Yellow
        }
    }
}

if ($conflicts -gt 0 -or $ruleConflicts -gt 0 -or
    ($Command -eq "Doctor" -and ($missing -gt 0 -or $ruleMissingOrStale -gt 0))) {
    exit 1
}
exit 0
