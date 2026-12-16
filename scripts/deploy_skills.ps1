[CmdletBinding()]
param(
    [string]$TargetHead,

    [string]$RuntimeRoot = "~/.claude/skills-runtime",

    [string]$LinkPath = "~/.claude/skills",

    [string]$LocalConfigPath,

    [ValidateRange(1, [int]::MaxValue)]
    [int]$KeepReleases = 5,

    [switch]$DryRun,

    [switch]$SkipSync,

    [string]$RepoRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $RepoRoot) {
    $RepoRoot = Join-Path $PSScriptRoot ".."
}

function Expand-PortablePath {
    param(
        [Parameter(Mandatory)][string]$PathValue,
        [Parameter(Mandatory)][string]$BasePath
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

function Get-NormalizedPath {
    param([Parameter(Mandatory)][string]$PathValue)

    return [System.IO.Path]::GetFullPath($PathValue).TrimEnd([char[]]@(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ))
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

function Test-PathInside {
    param(
        [Parameter(Mandatory)][string]$ChildPath,
        [Parameter(Mandatory)][string]$ParentPath
    )

    $child = Get-NormalizedPath $ChildPath
    $parent = Get-NormalizedPath $ParentPath
    if (Test-SamePath $child $parent) {
        return $true
    }
    $prefix = $parent + [System.IO.Path]::DirectorySeparatorChar
    return $child.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ObjectProperty {
    param(
        [Parameter(Mandatory)][object]$Object,
        [Parameter(Mandatory)][string]$Name
    )

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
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

function Remove-ExistingLink {
    param([Parameter(Mandatory)][string]$TargetLinkPath)

    $item = Get-Item -LiteralPath $TargetLinkPath -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to remove a non-link path: $TargetLinkPath"
    }
    if ($item.PSIsContainer) {
        [System.IO.Directory]::Delete($item.FullName)
    } else {
        [System.IO.File]::Delete($item.FullName)
    }
}

function Assert-SafeManagedPath {
    param(
        [Parameter(Mandatory)][string]$PathValue,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$SourceRepo
    )

    $normalized = Get-NormalizedPath $PathValue
    $volumeRoot = Get-NormalizedPath ([System.IO.Path]::GetPathRoot($normalized))
    if (Test-SamePath $normalized $volumeRoot) {
        throw "Refusing to use filesystem root as ${Label}: $normalized"
    }
    $userProfile = Get-NormalizedPath ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile))
    if (Test-SamePath $normalized $userProfile) {
        throw "Refusing to use user profile itself as ${Label}: $normalized"
    }
    if (Test-PathInside -ChildPath $normalized -ParentPath $SourceRepo) {
        throw "Refusing to place ${Label} inside the source repository: $normalized"
    }
}

function Set-TreeReadOnly {
    param([Parameter(Mandatory)][string]$RootDir)

    foreach ($file in [System.IO.Directory]::EnumerateFiles($RootDir, "*", [System.IO.SearchOption]::AllDirectories)) {
        $attr = [System.IO.File]::GetAttributes($file)
        if (-not ($attr -band [System.IO.FileAttributes]::ReadOnly)) {
            [System.IO.File]::SetAttributes($file, ($attr -bor [System.IO.FileAttributes]::ReadOnly))
        }
    }
}

function Clear-TreeReadOnly {
    param([Parameter(Mandatory)][string]$RootDir)

    foreach ($file in [System.IO.Directory]::EnumerateFiles($RootDir, "*", [System.IO.SearchOption]::AllDirectories)) {
        $attr = [System.IO.File]::GetAttributes($file)
        if ($attr -band [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($file, ($attr -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
    }
    foreach ($dir in [System.IO.Directory]::EnumerateDirectories($RootDir, "*", [System.IO.SearchOption]::AllDirectories)) {
        $attr = [System.IO.File]::GetAttributes($dir)
        if ($attr -band [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($dir, ($attr -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
    }
    $rootAttr = [System.IO.File]::GetAttributes($RootDir)
    if ($rootAttr -band [System.IO.FileAttributes]::ReadOnly) {
        [System.IO.File]::SetAttributes($RootDir, ($rootAttr -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
    }
}

function Remove-ReadOnlyDirectory {
    param([Parameter(Mandatory)][string]$DirPath)

    if (-not (Test-Path -LiteralPath $DirPath -PathType Container)) {
        return
    }
    Clear-TreeReadOnly -RootDir $DirPath
    [System.IO.Directory]::Delete($DirPath, $true)
}

function ConvertTo-UtcTimestamp {
    param([object]$Value)

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [DateTimeOffset]) {
        return $Value.ToUniversalTime()
    }
    if ($Value -is [DateTime]) {
        $dt = if ($Value.Kind -eq [DateTimeKind]::Unspecified) {
            [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc)
        } else {
            $Value.ToUniversalTime()
        }
        return [DateTimeOffset]$dt
    }
    $str = [string]$Value
    if (-not $str) {
        return $null
    }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([DateTimeOffset]::TryParse($str, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Get-ReleaseEntries {
    param([Parameter(Mandatory)][string]$ReleasesDir)

    if (-not (Test-Path -LiteralPath $ReleasesDir -PathType Container)) {
        return @()
    }

    $entries = @()
    foreach ($dir in @(Get-ChildItem -LiteralPath $ReleasesDir -Directory -Force)) {
        if ($dir.Name.StartsWith(".")) {
            continue
        }
        $metaPath = Join-Path $dir.FullName ".deploy-meta.json"
        $isReleaseName = $dir.Name -match "^[0-9a-fA-F]{7,40}$"
        $hasMeta = Test-Path -LiteralPath $metaPath -PathType Leaf
        if (-not $isReleaseName -and -not $hasMeta) {
            continue
        }

        $sortTime = [DateTimeOffset]$dir.LastWriteTimeUtc
        if ($hasMeta) {
            try {
                $metaObj = [System.IO.File]::ReadAllText($metaPath) | ConvertFrom-Json
                $metaTime = ConvertTo-UtcTimestamp (Get-ObjectProperty $metaObj "deployedAt")
                if ($null -ne $metaTime) {
                    $sortTime = $metaTime
                }
            } catch {
                # Fall back to directory timestamp if metadata is unreadable.
            }
        }

        $entries += [PSCustomObject]@{
            Name = $dir.Name
            FullName = Get-NormalizedPath $dir.FullName
            SortTime = $sortTime
        }
    }

    return @(
        $entries | Sort-Object -Property @(
            @{ Expression = { $_.SortTime.UtcTicks }; Descending = $true },
            @{ Expression = { $_.Name }; Descending = $true }
        )
    )
}

function Get-CleanupCandidates {
    param(
        [Parameter(Mandatory)][string]$ReleasesDir,
        [Parameter(Mandatory)][int]$KeepCount,
        [AllowEmptyCollection()][string[]]$ProtectedPaths
    )

    $allEntries = @(Get-ReleaseEntries -ReleasesDir $ReleasesDir)
    if ($allEntries.Count -le $KeepCount) {
        return @()
    }

    $candidates = @()
    for ($i = $KeepCount; $i -lt $allEntries.Count; $i += 1) {
        $entry = $allEntries[$i]
        $isProtected = $false
        foreach ($protected in @($ProtectedPaths)) {
            if ($protected -and (Test-SamePath $entry.FullName $protected)) {
                $isProtected = $true
                break
            }
        }
        if (-not $isProtected) {
            $candidates += $entry
        }
    }
    return @($candidates)
}

function Invoke-GitCapture {
    param(
        [Parameter(Mandatory)][string]$RepoDir,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & git -C $RepoDir @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $text = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output = $text.Trim()
    }
}

$resolvedRepoRoot = Get-NormalizedPath $RepoRoot
if (-not (Test-Path -LiteralPath $resolvedRepoRoot -PathType Container)) {
    throw "Source repository directory not found: $resolvedRepoRoot"
}

$gitDirCheck = Invoke-GitCapture -RepoDir $resolvedRepoRoot -Arguments @("rev-parse", "--git-dir")
if ($gitDirCheck.ExitCode -ne 0) {
    throw "Not a valid Git repository: $resolvedRepoRoot ($($gitDirCheck.Output))"
}

$resolvedRuntimeRoot = Get-NormalizedPath (Expand-PortablePath -PathValue $RuntimeRoot -BasePath $resolvedRepoRoot)
$resolvedLinkPath = Get-NormalizedPath (Expand-PortablePath -PathValue $LinkPath -BasePath $resolvedRepoRoot)
$releasesDir = Get-NormalizedPath (Join-Path $resolvedRuntimeRoot "releases")

Assert-SafeManagedPath -PathValue $resolvedRuntimeRoot -Label "RuntimeRoot" -SourceRepo $resolvedRepoRoot
Assert-SafeManagedPath -PathValue $resolvedLinkPath -Label "LinkPath" -SourceRepo $resolvedRepoRoot
if (Test-PathInside -ChildPath $resolvedLinkPath -ParentPath $releasesDir) {
    throw "Refusing to place LinkPath inside releases directory: $resolvedLinkPath"
}

$explicitLocalConfig = $PSBoundParameters.ContainsKey("LocalConfigPath") -and $LocalConfigPath -and $LocalConfigPath.Trim()
$resolvedLocalConfigPath = $null
if ($explicitLocalConfig) {
    $candidateLocalConfig = Get-NormalizedPath (Expand-PortablePath -PathValue $LocalConfigPath.Trim() -BasePath $resolvedRepoRoot)
    if (-not (Test-Path -LiteralPath $candidateLocalConfig -PathType Leaf)) {
        throw "Specified LocalConfigPath does not exist: $candidateLocalConfig"
    }
    $resolvedLocalConfigPath = $candidateLocalConfig
} else {
    $defaultLocalConfig = Get-NormalizedPath (Join-Path $resolvedRepoRoot "sync.local.json")
    if (Test-Path -LiteralPath $defaultLocalConfig -PathType Leaf) {
        $resolvedLocalConfigPath = $defaultLocalConfig
    }
}

$rawTarget = $null
$targetSource = $null
if ($TargetHead -and $TargetHead.Trim()) {
    $rawTarget = $TargetHead.Trim()
    $targetSource = "parameter"
} elseif ($env:CODEX_TASKBOARD_DEPLOY_TARGET_HEAD -and $env:CODEX_TASKBOARD_DEPLOY_TARGET_HEAD.Trim()) {
    $rawTarget = $env:CODEX_TASKBOARD_DEPLOY_TARGET_HEAD.Trim()
    $targetSource = "env:CODEX_TASKBOARD_DEPLOY_TARGET_HEAD"
} else {
    $rawTarget = "HEAD"
    $targetSource = "git HEAD"
}

$commitCheck = Invoke-GitCapture -RepoDir $resolvedRepoRoot -Arguments @("rev-parse", "--verify", "--quiet", ($rawTarget + "^{commit}"))
if ($commitCheck.ExitCode -ne 0 -or $commitCheck.Output -notmatch "^[0-9a-fA-F]{40}$") {
    throw "TargetHead '$rawTarget' (from $targetSource) does not resolve to a valid commit in $resolvedRepoRoot"
}
$fullSha = $commitCheck.Output.ToLowerInvariant()
$shortSha = $fullSha.Substring(0, 12)
$releaseDir = Get-NormalizedPath (Join-Path $releasesDir $shortSha)

# Fail-closed preflight on LinkPath before any disk writes.
$existingLink = Get-Item -LiteralPath $resolvedLinkPath -Force -ErrorAction SilentlyContinue
$previousLinkTarget = $null
if ($null -ne $existingLink) {
    if (-not ($existingLink.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to overwrite non-link path at LinkPath (real directory or regular file): $resolvedLinkPath"
    }
    $previousLinkTarget = Get-LinkTarget $existingLink
}

# Preflight on target release directory for idempotent reuse vs corruption.
$reuseExistingRelease = $false
$existingReleaseItem = Get-Item -LiteralPath $releaseDir -Force -ErrorAction SilentlyContinue
if ($null -ne $existingReleaseItem) {
    if (-not $existingReleaseItem.PSIsContainer -or
        ($existingReleaseItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Target release path exists and is not a normal directory: $releaseDir"
    }
    $metaPath = Join-Path $releaseDir ".deploy-meta.json"
    if (-not (Test-Path -LiteralPath $metaPath -PathType Leaf)) {
        throw "Existing release directory is missing .deploy-meta.json: $releaseDir"
    }
    try {
        $existingMeta = [System.IO.File]::ReadAllText($metaPath) | ConvertFrom-Json
    } catch {
        throw "Existing release .deploy-meta.json is malformed: $metaPath"
    }
    $existingCommit = [string](Get-ObjectProperty $existingMeta "commit")
    if (-not [string]::Equals($existingCommit, $fullSha, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Existing release directory commit mismatch ($existingCommit != $fullSha): $releaseDir"
    }
    $reuseExistingRelease = $true
}

$legacyPaths = @($resolvedRepoRoot)
if (-not (Test-SamePath $resolvedLinkPath $resolvedRepoRoot) -and
    -not (Test-SamePath $resolvedLinkPath $releaseDir)) {
    $legacyPaths += $resolvedLinkPath
}

Write-Host "source_repo: $resolvedRepoRoot"
Write-Host "target_head: $rawTarget ($targetSource)"
Write-Host "commit: $fullSha"
Write-Host "short_commit: $shortSha"
Write-Host "runtime_root: $resolvedRuntimeRoot"
Write-Host "release_dir: $releaseDir"
Write-Host "link_path: $resolvedLinkPath"
Write-Host "keep_releases: $KeepReleases"
if ($resolvedLocalConfigPath) {
    Write-Host "local_config: $resolvedLocalConfigPath"
} else {
    Write-Host "local_config: not configured"
}
if ($DryRun) {
    Write-Host "mode: DRY-RUN"
}
Write-Host "---"

if ($DryRun) {
    if ($reuseExistingRelease) {
        Write-Host "[dry-run] snapshot: would reuse existing release -> $releaseDir"
    } else {
        Write-Host "[dry-run] snapshot: would export read-only archive -> $releaseDir"
    }

    if ($null -eq $existingLink) {
        Write-Host "[dry-run] link: would create junction $resolvedLinkPath -> $releaseDir"
    } elseif ($previousLinkTarget -and (Test-SamePath $previousLinkTarget $releaseDir)) {
        Write-Host "[dry-run] link: already points to $releaseDir (no-op)"
    } else {
        Write-Host "[dry-run] link: would switch junction $resolvedLinkPath ($previousLinkTarget -> $releaseDir)"
    }

    if ($SkipSync) {
        Write-Host "[dry-run] sync: skipped (-SkipSync)"
    } else {
        $plannedSync = Join-Path $releaseDir "scripts\sync_skills.ps1"
        $localInfo = if ($resolvedLocalConfigPath) { " -LocalConfigPath '$resolvedLocalConfigPath'" } else { "" }
        $legacyInfo = ($legacyPaths | ForEach-Object { "'$_'" }) -join ", "
        Write-Host "[dry-run] sync: would run $plannedSync -Command Sync -Scope All -RepairLinks$localInfo -LegacySourcePaths $legacyInfo"
    }

    $protected = @($releaseDir)
    $existingAfter = @(Get-ReleaseEntries -ReleasesDir $releasesDir)
    $plannedKeep = if ($reuseExistingRelease) { $KeepReleases } else { [Math]::Max(0, $KeepReleases - 1) }
    $plannedRemovals = @()
    if ($existingAfter.Count -gt $plannedKeep) {
        for ($i = $plannedKeep; $i -lt $existingAfter.Count; $i += 1) {
            if (-not (Test-SamePath $existingAfter[$i].FullName $releaseDir)) {
                $plannedRemovals += $existingAfter[$i]
            }
        }
    }
    if ($plannedRemovals.Count -eq 0) {
        Write-Host "[dry-run] cleanup: no old releases to remove"
    } else {
        foreach ($rem in $plannedRemovals) {
            Write-Host "[dry-run] cleanup: would remove old release -> $($rem.FullName)"
        }
    }
    exit 0
}

# Step 1: Export immutable read-only snapshot if not already present.
if ($reuseExistingRelease) {
    Write-Host "[snapshot] reusing existing release -> $releaseDir"
} else {
    if (-not (Test-Path -LiteralPath $releasesDir -PathType Container)) {
        New-Item -ItemType Directory -Path $releasesDir -Force | Out-Null
    }

    $guid = [System.Guid]::NewGuid().ToString("N")
    $stagingDir = Get-NormalizedPath (Join-Path $releasesDir (".staging-" + $shortSha + "-" + $guid))
    $archiveZip = Get-NormalizedPath (Join-Path $releasesDir (".archive-" + $shortSha + "-" + $guid + ".zip"))
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    try {
        $archiveRes = Invoke-GitCapture -RepoDir $resolvedRepoRoot -Arguments @("archive", "--format=zip", "--output", $archiveZip, $fullSha)
        if ($archiveRes.ExitCode -ne 0) {
            throw "git archive failed for ${fullSha}: $($archiveRes.Output)"
        }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($archiveZip, $stagingDir, [System.Text.Encoding]::UTF8)
        if (-not (Test-Path -LiteralPath $stagingDir -PathType Container)) {
            New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
        }

        $meta = [ordered]@{
            commit = $fullSha
            shortCommit = $shortSha
            deployedAt = [DateTimeOffset]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffffffZ", [System.Globalization.CultureInfo]::InvariantCulture)
            sourceRepo = $resolvedRepoRoot
        }
        $metaJson = (($meta | ConvertTo-Json -Depth 5) -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllText((Join-Path $stagingDir ".deploy-meta.json"), $metaJson, $utf8NoBom)

        Set-TreeReadOnly -RootDir $stagingDir
        try {
            [System.IO.Directory]::Move($stagingDir, $releaseDir)
            Write-Host "[snapshot] exported read-only release -> $releaseDir" -ForegroundColor Green
        } catch {
            $raceMetaPath = Join-Path $releaseDir ".deploy-meta.json"
            if (Test-Path -LiteralPath $raceMetaPath -PathType Leaf) {
                $raceMeta = [System.IO.File]::ReadAllText($raceMetaPath) | ConvertFrom-Json
                if ([string]::Equals([string](Get-ObjectProperty $raceMeta "commit"), $fullSha, [System.StringComparison]::OrdinalIgnoreCase)) {
                    Write-Host "[snapshot] reusing concurrently created release -> $releaseDir"
                } else {
                    throw
                }
            } else {
                throw
            }
        }
    } finally {
        if (Test-Path -LiteralPath $archiveZip) {
            Remove-Item -LiteralPath $archiveZip -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stagingDir -PathType Container) {
            try {
                Remove-ReadOnlyDirectory -DirPath $stagingDir
            } catch {
                Write-Warning "Failed to clean up staging directory '$stagingDir': $($_.Exception.Message)"
            }
        }
    }
}

# Step 2: Safely switch LinkPath junction to the target release.
if ($null -eq $existingLink) {
    $linkParent = Split-Path -Parent $resolvedLinkPath
    if ($linkParent -and -not (Test-Path -LiteralPath $linkParent -PathType Container)) {
        New-Item -ItemType Directory -Path $linkParent -Force | Out-Null
    }
    New-Item -ItemType Junction -Path $resolvedLinkPath -Target $releaseDir | Out-Null
    Write-Host "[link] created junction $resolvedLinkPath -> $releaseDir" -ForegroundColor Green
} elseif ($previousLinkTarget -and (Test-SamePath $previousLinkTarget $releaseDir)) {
    Write-Host "[link] OK -> $releaseDir (unchanged)"
} else {
    Remove-ExistingLink -TargetLinkPath $resolvedLinkPath
    try {
        New-Item -ItemType Junction -Path $resolvedLinkPath -Target $releaseDir | Out-Null
    } catch {
        if ($previousLinkTarget -and (Test-Path -LiteralPath $previousLinkTarget -PathType Container)) {
            try {
                New-Item -ItemType Junction -Path $resolvedLinkPath -Target $previousLinkTarget | Out-Null
            } catch {
                # Best effort rollback of previous link.
            }
        }
        throw
    }
    Write-Host "[link] switched junction $resolvedLinkPath -> $releaseDir" -ForegroundColor Green
}

# Step 3: Run sync_skills.ps1 from the new snapshot to refresh all clients.
if ($SkipSync) {
    Write-Host "[sync] skipped (-SkipSync)"
} else {
    $snapshotSyncScript = Join-Path $releaseDir "scripts\sync_skills.ps1"
    if (-not (Test-Path -LiteralPath $snapshotSyncScript -PathType Leaf)) {
        throw "Snapshot is missing scripts/sync_skills.ps1: $snapshotSyncScript"
    }

    $syncParams = @{
        Command = "Sync"
        Scope = "All"
        RepairLinks = $true
        LegacySourcePaths = $legacyPaths
    }
    if ($resolvedLocalConfigPath) {
        $syncParams["LocalConfigPath"] = $resolvedLocalConfigPath
    }

    Write-Host "[sync] running snapshot sync_skills.ps1 -> $snapshotSyncScript"
    $global:LASTEXITCODE = 0
    & $snapshotSyncScript @syncParams
    $syncExitCode = $LASTEXITCODE
    if ($syncExitCode -ne 0) {
        throw "Snapshot sync_skills.ps1 failed with exit code $syncExitCode"
    }
}

# Step 4: Clean up old releases beyond KeepReleases, never removing the active release.
$protectedPaths = @($releaseDir)
$currentLinkItem = Get-Item -LiteralPath $resolvedLinkPath -Force -ErrorAction SilentlyContinue
if ($null -ne $currentLinkItem) {
    $activeLinkTarget = Get-LinkTarget $currentLinkItem
    if ($activeLinkTarget) {
        $protectedPaths += $activeLinkTarget
    }
}

$cleanupCandidates = @(Get-CleanupCandidates -ReleasesDir $releasesDir -KeepCount $KeepReleases -ProtectedPaths $protectedPaths)
$removedCount = 0
$failedRemovals = 0
foreach ($candidate in $cleanupCandidates) {
    try {
        Remove-ReadOnlyDirectory -DirPath $candidate.FullName
        Write-Host "[cleanup] removed old release -> $($candidate.FullName)"
        $removedCount += 1
    } catch {
        Write-Warning "Failed to remove old release '$($candidate.FullName)' (may be in use): $($_.Exception.Message)"
        $failedRemovals += 1
    }
}
if ($cleanupCandidates.Count -eq 0) {
    Write-Host "[cleanup] no old releases to remove"
} else {
    Write-Host "[cleanup] removed $removedCount old release(s), warnings $failedRemovals"
}

Write-Host "---"
Write-Host "Deploy completed: $shortSha -> $releaseDir" -ForegroundColor Green
