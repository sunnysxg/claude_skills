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
        $isReleaseName = $dir.Name -match "^[0-9a-fA-F]{7,40}(?:-[0-9a-fA-F]{8})?$"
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

function Format-ProcessArg {
    param([Parameter(Mandatory)][string]$Arg)

    if ($Arg.Length -eq 0) {
        return '""'
    }
    if ($Arg -notmatch '[\s"]') {
        return $Arg
    }
    $escaped = $Arg -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Invoke-GitUtf8Capture {
    param(
        [Parameter(Mandatory)][string]$RepoDir,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $allArgs = @("-C", $RepoDir) + $Arguments
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "git"
    $psi.Arguments = (($allArgs | ForEach-Object { Format-ProcessArg $_ }) -join " ")
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $exitCode = $proc.ExitCode
    $proc.Dispose()

    return [PSCustomObject]@{
        ExitCode = $exitCode
        StdOut = $stdout
        StdErr = $stderr
    }
}

function Test-ShouldSkipLocalSkillSegment {
    param([Parameter(Mandatory)][string]$Name)

    if ($Name.Equals("__pycache__", [System.StringComparison]::OrdinalIgnoreCase) -or
        $Name.Equals(".git", [System.StringComparison]::OrdinalIgnoreCase) -or
        $Name.Equals(".DS_Store", [System.StringComparison]::OrdinalIgnoreCase) -or
        $Name.Equals("Thumbs.db", [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    if ($Name.EndsWith(".pyc", [System.StringComparison]::OrdinalIgnoreCase) -or
        $Name.EndsWith(".pyo", [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    return $false
}

function Get-LocalSkillRegularFiles {
    param([Parameter(Mandatory)][string]$SourceDir, [switch]$RequirePlainTree)

    $fileMap = New-Object "System.Collections.Generic.SortedDictionary[string, object]" ([System.StringComparer]::Ordinal)
    $stack = New-Object "System.Collections.Generic.Stack[object]"
    $stack.Push([PSCustomObject]@{ DirPath = $SourceDir; RelPrefix = "" })

    while ($stack.Count -gt 0) {
        $current = $stack.Pop()
        $dirInfo = New-Object System.IO.DirectoryInfo($current.DirPath)
        if ($RequirePlainTree -and ($dirInfo.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Handoff refuses redirected directory: $($dirInfo.FullName)"
        }
        foreach ($entry in $dirInfo.GetFileSystemInfos()) {
            if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or
                (Test-ShouldSkipLocalSkillSegment -Name $entry.Name)) {
                if ($RequirePlainTree) { throw "Handoff refuses unverified entry: $($entry.FullName)" }
                continue
            }
            $relPath = if ($current.RelPrefix) { $current.RelPrefix + "/" + $entry.Name } else { $entry.Name }
            if ($entry -is [System.IO.DirectoryInfo]) {
                $stack.Push([PSCustomObject]@{ DirPath = $entry.FullName; RelPrefix = $relPath })
            } elseif ($entry -is [System.IO.FileInfo]) {
                $fileMap[$relPath] = [PSCustomObject]@{
                    RelPath = $relPath
                    FullPath = $entry.FullName
                    Length = [int64]$entry.Length
                }
            }
        }
    }

    $result = New-Object "System.Collections.Generic.List[object]"
    foreach ($item in $fileMap.Values) {
        $result.Add($item)
    }
    return ,$result.ToArray()
}

function Get-LocalSkillsFingerprint {
    param([AllowEmptyCollection()][object[]]$ActiveLocalSkills)

    if ($null -eq $ActiveLocalSkills -or $ActiveLocalSkills.Count -eq 0) {
        return [PSCustomObject]@{
            Hash = $null
            Names = [string[]]@()
            SkillFilePlans = @()
        }
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $newlineBytes = $utf8NoBom.GetBytes("`n")
    $buffer = New-Object byte[] 65536
    $hasher = [System.Security.Cryptography.IncrementalHash]::CreateHash(
        [System.Security.Cryptography.HashAlgorithmName]::SHA256
    )
    $names = New-Object "System.Collections.Generic.List[string]"
    $plans = New-Object "System.Collections.Generic.List[object]"

    try {
        foreach ($skill in $ActiveLocalSkills) {
            $names.Add([string]$skill.Name)
            $files = Get-LocalSkillRegularFiles -SourceDir $skill.SourcePath
            $hasSkillMd = $false
            foreach ($f in $files) {
                if ($f.RelPath -ceq "SKILL.md") {
                    $hasSkillMd = $true
                    break
                }
            }
            if (-not $hasSkillMd) {
                throw "Local skill is missing regular file SKILL.md: $($skill.Name) ($($skill.SourcePath))"
            }
            $plans.Add([PSCustomObject]@{
                Name = [string]$skill.Name
                SourcePath = [string]$skill.SourcePath
                Files = $files
            })
            foreach ($file in $files) {
                $header = "$($skill.Name)`0$($file.RelPath)`0$($file.Length)`0"
                $headerBytes = $utf8NoBom.GetBytes($header)
                $hasher.AppendData($headerBytes)
                $stream = [System.IO.File]::OpenRead($file.FullPath)
                try {
                    while (($bytesRead = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        $hasher.AppendData($buffer, 0, $bytesRead)
                    }
                } finally {
                    $stream.Dispose()
                }
                $hasher.AppendData($newlineBytes)
            }
        }
        $hashBytes = $hasher.GetHashAndReset()
        $hashHex = ([System.BitConverter]::ToString($hashBytes) -replace "-", "").ToLowerInvariant()
    } finally {
        $hasher.Dispose()
    }

    return [PSCustomObject]@{
        Hash = $hashHex
        Names = $names.ToArray()
        SkillFilePlans = $plans.ToArray()
    }
}

function Test-LocalSkillOverrideEnabled {
    param(
        [AllowNull()][object]$LocalConfig,
        [Parameter(Mandatory)][string]$SkillName
    )

    if ($null -eq $LocalConfig) {
        return $true
    }
    $localSkillsOverrides = Get-ObjectProperty $LocalConfig "skills"
    if ($null -eq $localSkillsOverrides) {
        return $true
    }
    $override = Get-ObjectProperty $localSkillsOverrides $SkillName
    if ($null -eq $override) {
        return $true
    }
    $enabled = Get-ObjectProperty $override "enabled"
    if ($null -eq $enabled) {
        return $true
    }
    return [bool]$enabled
}

function Test-DeployMetaMatch {
    param(
        [Parameter(Mandatory)][object]$MetaObject,
        [Parameter(Mandatory)][string]$ExpectedCommit,
        [AllowNull()][object]$ExpectedLocalSkillsHash
    )

    $existingCommit = [string](Get-ObjectProperty $MetaObject "commit")
    if (-not [string]::Equals($existingCommit, $ExpectedCommit, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    $expectedHash = if ($null -eq $ExpectedLocalSkillsHash -or [string]::IsNullOrWhiteSpace([string]$ExpectedLocalSkillsHash)) {
        $null
    } else {
        [string]$ExpectedLocalSkillsHash
    }
    $existingHashObj = Get-ObjectProperty $MetaObject "localSkillsHash"
    $existingHash = if ($null -eq $existingHashObj -or [string]::IsNullOrWhiteSpace([string]$existingHashObj)) {
        $null
    } else {
        [string]$existingHashObj
    }
    if ($null -eq $expectedHash) {
        return ($null -eq $existingHash)
    }
    if ($null -eq $existingHash) {
        return $false
    }
    return [string]::Equals($existingHash, $expectedHash, [System.StringComparison]::OrdinalIgnoreCase)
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
    $runtimeLocalConfig = Get-NormalizedPath (Join-Path $resolvedRuntimeRoot "sync.local.json")
    $repoLocalConfig = Get-NormalizedPath (Join-Path $resolvedRepoRoot "sync.local.json")
    if (Test-Path -LiteralPath $runtimeLocalConfig -PathType Leaf) {
        $resolvedLocalConfigPath = $runtimeLocalConfig
    } elseif (Test-Path -LiteralPath $repoLocalConfig -PathType Leaf) {
        $resolvedLocalConfigPath = $repoLocalConfig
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

# Read target commit's skills.manifest.json and top-level tree entries for fail-closed local_skills validation.
$manifestShow = Invoke-GitUtf8Capture -RepoDir $resolvedRepoRoot -Arguments @("show", "${fullSha}:skills.manifest.json")
if ($manifestShow.ExitCode -ne 0) {
    throw "Failed to read skills.manifest.json from commit ${fullSha}: $($manifestShow.StdErr.Trim())"
}
try {
    $targetManifest = $manifestShow.StdOut | ConvertFrom-Json
} catch {
    throw "skills.manifest.json in commit $fullSha is not valid JSON: $($_.Exception.Message)"
}
$supportedPlatforms = @($targetManifest.supported_platforms | ForEach-Object { [string]$_ })
$manifestClientNames = @($targetManifest.clients.PSObject.Properties | ForEach-Object { $_.Name })
$publicManifestNames = @{}
foreach ($skill in @($targetManifest.skills)) {
    if ($null -ne $skill -and $skill.name) {
        $publicManifestNames[[string]$skill.name] = $true
    }
}
foreach ($alias in @($targetManifest.aliases)) {
    if ($null -ne $alias -and $alias.name) {
        $publicManifestNames[[string]$alias.name] = $true
    }
}

$treeList = Invoke-GitUtf8Capture -RepoDir $resolvedRepoRoot -Arguments @("ls-tree", "--name-only", $fullSha)
if ($treeList.ExitCode -ne 0) {
    throw "Failed to list top-level entries for commit ${fullSha}: $($treeList.StdErr.Trim())"
}
$archiveTopLevelNames = @{}
foreach ($line in ($treeList.StdOut -split "\r?\n")) {
    $trimmedLine = $line.Trim()
    if ($trimmedLine) {
        $archiveTopLevelNames[$trimmedLine] = $true
    }
}

$activeLocalSkills = @()
$boardDeploy = $targetSource -eq "env:CODEX_TASKBOARD_DEPLOY_TARGET_HEAD"
$interrupted = $null
if ($resolvedLocalConfigPath) {
    try {
        $localConfig = [System.IO.File]::ReadAllText($resolvedLocalConfigPath) | ConvertFrom-Json
    } catch {
        throw "LocalConfigPath is not valid JSON: $resolvedLocalConfigPath ($($_.Exception.Message))"
    }
    if ($null -eq $localConfig -or ($localConfig -is [System.Array]) -or ($localConfig -is [string]) -or ($localConfig -is [ValueType])) {
        throw "LocalConfigPath root must be a JSON object: $resolvedLocalConfigPath"
    }

    $localSkillsProp = $localConfig.PSObject.Properties["local_skills"]
    if ($null -ne $localSkillsProp -and $null -ne $localSkillsProp.Value) {
        if (-not ($localSkillsProp.Value -is [System.Array])) {
            throw "local_skills in $resolvedLocalConfigPath must be a JSON array"
        }
        $localConfigDir = Split-Path -Parent $resolvedLocalConfigPath
        $seenLocalNames = @{}
        $activeLocalSkillsMap = New-Object "System.Collections.Generic.SortedDictionary[string, object]" ([System.StringComparer]::Ordinal)

        foreach ($entry in $localSkillsProp.Value) {
            if ($null -eq $entry -or ($entry -is [System.Array]) -or ($entry -is [string]) -or ($entry -is [ValueType])) {
                throw "Each item in local_skills must be a JSON object"
            }
            $name = [string](Get-ObjectProperty $entry "name")
            if ($name -notmatch "^[a-z0-9][a-z0-9-]{0,63}$") {
                throw "Invalid local skill name: '$name'"
            }
            if ($seenLocalNames.ContainsKey($name)) {
                throw "Duplicate local skill name in local_skills: $name"
            }
            $seenLocalNames[$name] = $true

            if ($publicManifestNames.ContainsKey($name)) {
                throw "Local skill name conflicts with public skills.manifest.json skill or alias: $name"
            }
            if ($archiveTopLevelNames.ContainsKey($name)) {
                throw "Local skill name conflicts with top-level entry in git archive: $name"
            }

            $rawSource = [string](Get-ObjectProperty $entry "source")
            if (-not $rawSource -or -not $rawSource.Trim()) {
                throw "Local skill must declare a non-empty source: $name"
            }

            $platformsProp = $entry.PSObject.Properties["platforms"]
            if ($null -eq $platformsProp -or $null -eq $platformsProp.Value) {
                $entryPlatforms = @("windows", "linux")
            } else {
                if (-not ($platformsProp.Value -is [System.Array]) -or $platformsProp.Value.Count -eq 0) {
                    throw "Local skill platforms must be a non-empty array: $name"
                }
                $entryPlatforms = @($platformsProp.Value | ForEach-Object { [string]$_ })
            }
            foreach ($p in $entryPlatforms) {
                if ($supportedPlatforms -notcontains $p) {
                    throw "Local skill declares an unsupported platform: $name -> $p"
                }
            }

            $targetsProp = $entry.PSObject.Properties["targets"]
            if ($null -eq $targetsProp -or $null -eq $targetsProp.Value) {
                $entryTargets = @("cursor", "codex", "antigravity")
            } else {
                if (-not ($targetsProp.Value -is [System.Array])) {
                    throw "Local skill targets must be an array: $name"
                }
                $entryTargets = @($targetsProp.Value | ForEach-Object { [string]$_ })
            }
            foreach ($t in $entryTargets) {
                if ($manifestClientNames -notcontains $t) {
                    throw "Local skill declares an undeclared target client: $name -> $t"
                }
            }

            $enabledProp = $entry.PSObject.Properties["enabled"]
            if ($null -eq $enabledProp -or $null -eq $enabledProp.Value) {
                $entryEnabled = $true
            } elseif ($enabledProp.Value -is [bool]) {
                $entryEnabled = [bool]$enabledProp.Value
            } else {
                throw "Local skill enabled must be a boolean: $name"
            }

            if (($entryPlatforms -contains "windows") -and $entryEnabled -and
                (Test-LocalSkillOverrideEnabled -LocalConfig $localConfig -SkillName $name)) {
                $expandedSource = Get-NormalizedPath (Expand-PortablePath -PathValue $rawSource.Trim() -BasePath $localConfigDir)
                if (-not (Test-Path -LiteralPath $expandedSource -PathType Container)) {
                    # A killed publisher may have completed only the first of the two directory moves.
                    $pending = Join-Path $resolvedRuntimeRoot ".pending-$name-$fullSha"
                    if (-not $boardDeploy -or $interrupted -or -not [IO.Directory]::Exists($pending)) {
                        throw "Local skill source directory not found: $name ($expandedSource)"
                    }
                    $interrupted = [pscustomobject]@{ Name = $name; Source = $expandedSource; Pending = $pending }
                    $expandedSource = $pending
                }
                if (-not (Test-Path -LiteralPath (Join-Path $expandedSource "SKILL.md") -PathType Leaf)) {
                    throw "Local skill is missing SKILL.md: $name ($expandedSource)"
                }
                $activeLocalSkillsMap[$name] = [PSCustomObject]@{
                    Name = $name
                    SourcePath = $expandedSource
                }
            }
        }

        $activeLocalSkills = @($activeLocalSkillsMap.Values)
    }
}

# Fail-closed preflight on LinkPath before any disk writes.
$existingLink = Get-Item -LiteralPath $resolvedLinkPath -Force -ErrorAction SilentlyContinue
$previousLinkTarget = $null
if ($null -ne $existingLink) {
    if (-not ($existingLink.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to overwrite non-link path at LinkPath (real directory or regular file): $resolvedLinkPath"
    }
    $previousLinkTarget = Get-LinkTarget $existingLink
}

$fingerprint = Get-LocalSkillsFingerprint -ActiveLocalSkills $activeLocalSkills
$localSkillsHash = $fingerprint.Hash
$localSkillNames = @($fingerprint.Names)
$handoff = $null
if ($boardDeploy -and $previousLinkTarget -and $localSkillsHash) {
    . (Join-Path $PSScriptRoot "local_skill_handoff.ps1")
    $handoff = Get-LocalSkillHandoff
    if ($handoff) {
        $localSkillsHash = $handoff.After
        Write-Host "[handoff] verified inputs for $($handoff.Name), expected bundle $localSkillsHash"
    }
}
if ($interrupted -and -not $handoff) { throw "Missing verified handoff for interrupted source replacement" }
$releaseId = if ($localSkillsHash) { "$shortSha-$($localSkillsHash.Substring(0, 8))" } else { $shortSha }
$releaseDir = Get-NormalizedPath (Join-Path $releasesDir $releaseId)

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
    if (-not (Test-DeployMetaMatch -MetaObject $existingMeta -ExpectedCommit $fullSha -ExpectedLocalSkillsHash $localSkillsHash)) {
        $existingCommit = [string](Get-ObjectProperty $existingMeta "commit")
        $existingHash = [string](Get-ObjectProperty $existingMeta "localSkillsHash")
        throw "Existing release directory metadata mismatch (commit '$existingCommit' vs '$fullSha', localSkillsHash '$existingHash' vs '$localSkillsHash'): $releaseDir"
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
Write-Host "release_id: $releaseId"
Write-Host "runtime_root: $resolvedRuntimeRoot"
Write-Host "release_dir: $releaseDir"
Write-Host "link_path: $resolvedLinkPath"
Write-Host "keep_releases: $KeepReleases"
if ($resolvedLocalConfigPath) {
    Write-Host "local_config: $resolvedLocalConfigPath"
} else {
    Write-Host "local_config: not configured"
}
if ($localSkillsHash) {
    Write-Host "local_skills: $($localSkillNames -join ', ')"
    Write-Host "local_skills_hash: $localSkillsHash"
} else {
    Write-Host "local_skills: none"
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
    $stagingDir = Get-NormalizedPath (Join-Path $releasesDir (".staging-" + $releaseId + "-" + $guid))
    $archiveZip = Get-NormalizedPath (Join-Path $releasesDir (".archive-" + $releaseId + "-" + $guid + ".zip"))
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

        foreach ($skillPlan in $fingerprint.SkillFilePlans) {
            $skillDestRoot = Join-Path $stagingDir $skillPlan.Name
            if (Test-Path -LiteralPath $skillDestRoot) {
                throw "Local skill name conflicts with extracted archive entry: $($skillPlan.Name)"
            }
            New-Item -ItemType Directory -Path $skillDestRoot -Force | Out-Null
            foreach ($file in $skillPlan.Files) {
                $relWinPath = $file.RelPath.Replace("/", [System.IO.Path]::DirectorySeparatorChar)
                $destFilePath = Join-Path $skillDestRoot $relWinPath
                $destParent = Split-Path -Parent $destFilePath
                if ($destParent -and -not (Test-Path -LiteralPath $destParent -PathType Container)) {
                    New-Item -ItemType Directory -Path $destParent -Force | Out-Null
                }
                [System.IO.File]::Copy($file.FullPath, $destFilePath, $false)
            }
        }

        if ($handoff) {
            if ($fingerprint.Hash -eq $handoff.Before) {
                Invoke-LocalSkillPatch (Join-Path $stagingDir $handoff.Name)
            }
            Assert-HandoffBundle $stagingDir $handoff.After
        }
        $meta = [ordered]@{
            commit = $fullSha
            shortCommit = $shortSha
            localSkillsHash = $localSkillsHash
            localSkills = @($localSkillNames)
            deployedAt = [DateTimeOffset]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffffffZ", [System.Globalization.CultureInfo]::InvariantCulture)
            sourceRepo = $resolvedRepoRoot
        }
        if ($handoff) { $meta["handoff"] = $handoff.Ticket }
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
                if (Test-DeployMetaMatch -MetaObject $raceMeta -ExpectedCommit $fullSha -ExpectedLocalSkillsHash $localSkillsHash) {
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

if ($handoff) {
    Assert-HandoffBundle $releaseDir $handoff.After
    & (Join-Path $releaseDir "scripts\sync_skills.ps1") -Command Sync -Scope All -RepairLinks -DryRun `
        -LocalConfigPath $resolvedLocalConfigPath -LegacySourcePaths $legacyPaths
    if ($LASTEXITCODE -ne 0) { throw "Handoff client preflight failed" }
}

function Switch-Snapshot {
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
}

if ($handoff) {
    Complete-LocalSkillHandoff
} else {
    Switch-Snapshot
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
Write-Host "Deploy completed: $releaseId -> $releaseDir" -ForegroundColor Green
