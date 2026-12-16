[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoScriptsDir = [System.IO.Path]::GetFullPath($PSScriptRoot)
$sourceDeployScript = Join-Path $repoScriptsDir "deploy_skills.ps1"
$sourceSyncScript = Join-Path $repoScriptsDir "sync_skills.ps1"

$tempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$tempRoot = Join-Path $tempBase ("claude-skills-deploy-test-" + [System.Guid]::NewGuid().ToString("N"))
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$testCount = 0

# Use the same PowerShell executable running this test (covers both PS 5.1 and PS 7).
$psExe = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh" } else { "powershell" }

function Write-Utf8 {
    param(
        [Parameter(Mandatory)][string]$PathValue,
        [AllowEmptyString()][string]$Content
    )

    $parent = Split-Path -Parent $PathValue
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($PathValue, $Content, $script:utf8NoBom)
}

function Assert-True {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )

    if (-not $Condition) {
        throw "ASSERTION FAILED: $Message"
    }
    $script:testCount += 1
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

function Get-LinkTarget {
    param([Parameter(Mandatory)][string]$PathValue)

    $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        return $null
    }
    $rawTarget = @($item.Target) | Select-Object -First 1
    if (-not $rawTarget) {
        return $null
    }
    if ($rawTarget.StartsWith("\??\")) {
        $rawTarget = $rawTarget.Substring(4)
    } elseif ($rawTarget.StartsWith("\\?\")) {
        $rawTarget = $rawTarget.Substring(4)
    }
    return Get-NormalizedPath $rawTarget
}

function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$RepoDir,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & git -C $RepoDir @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    $text = (@($out) | ForEach-Object { [string]$_ }) -join "`n"
    if ($code -ne 0) {
        throw "git $($Arguments -join ' ') failed ($code): $text"
    }
    return $text.Trim()
}

function Invoke-Script {
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [hashtable]$EnvOverrides = @{}
    )

    $savedEnv = @{}
    foreach ($key in $EnvOverrides.Keys) {
        $savedEnv[$key] = [Environment]::GetEnvironmentVariable($key, "Process")
        [Environment]::SetEnvironmentVariable($key, $EnvOverrides[$key], "Process")
    }

    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $fullArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $ScriptPath) + $Arguments
        $output = & $script:psExe @fullArgs 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
        foreach ($key in $savedEnv.Keys) {
            [Environment]::SetEnvironmentVariable($key, $savedEnv[$key], "Process")
        }
    }

    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output = $output
    }
}

function Remove-TreeSafe {
    param([Parameter(Mandatory)][string]$RootDir)

    if (-not (Test-Path -LiteralPath $RootDir)) {
        return
    }
    # First remove all reparse points (junctions) without recursing into targets.
    $allItems = @(Get-ChildItem -LiteralPath $RootDir -Recurse -Force -ErrorAction SilentlyContinue)
    foreach ($item in $allItems) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            try {
                if ($item.PSIsContainer) {
                    [System.IO.Directory]::Delete($item.FullName)
                } else {
                    [System.IO.File]::Delete($item.FullName)
                }
            } catch {
                # Ignore already removed items.
            }
        }
    }
    foreach ($file in [System.IO.Directory]::EnumerateFiles($RootDir, "*", [System.IO.SearchOption]::AllDirectories)) {
        try {
            $attr = [System.IO.File]::GetAttributes($file)
            if ($attr -band [System.IO.FileAttributes]::ReadOnly) {
                [System.IO.File]::SetAttributes($file, ($attr -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
            }
        } catch {
            # Ignore.
        }
    }
    Remove-Item -LiteralPath $RootDir -Recurse -Force -ErrorAction SilentlyContinue
}

$lockStream = $null

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null

    $tempRepo = Join-Path $tempRoot "repo"
    $runtimeRoot = Join-Path $tempRoot "runtime"
    $linkPath = Join-Path $tempRoot "claude\skills"
    $clientsRoot = Join-Path $tempRoot "clients"
    $cursorSkillsDir = Join-Path $clientsRoot "cursor\skills"
    $cursorRulePath = Join-Path $clientsRoot "cursor\rules\claude-skills-common.mdc"
    $codexSkillsDir = Join-Path $clientsRoot "codex\skills"
    $codexRulePath = Join-Path $clientsRoot "codex\AGENTS.md"
    $agyRulePath = Join-Path $clientsRoot "antigravity\AGENTS.md"
    $agySkillsJsonPath = Join-Path $clientsRoot "antigravity\config\skills.json"
    $agyIncludeLine = "@[Global Common Rules]($($linkPath.Replace('\', '/'))/global/COMMON.md)"

    $cjkRuleA = "- " + [char]0x7248 + [char]0x672C + "A" + [char]0x89C4 + [char]0x5219
    $cjkRuleB = "- " + [char]0x7248 + [char]0x672C + "B" + [char]0x65B0 + [char]0x89C4 + [char]0x5219

    # Initialize isolated Git repository with real deploy/sync scripts and isolated manifest.
    New-Item -ItemType Directory -Path (Join-Path $tempRepo "scripts") -Force | Out-Null
    Copy-Item -LiteralPath $sourceDeployScript -Destination (Join-Path $tempRepo "scripts\deploy_skills.ps1")
    Copy-Item -LiteralPath $sourceSyncScript -Destination (Join-Path $tempRepo "scripts\sync_skills.ps1")

    $tempDeployScript = Join-Path $tempRepo "scripts\deploy_skills.ps1"

    function Write-IsolatedManifest {
        param([string[]]$SkillNames)

        $skillEntries = @()
        foreach ($sn in $SkillNames) {
            $skillEntries += [ordered]@{
                name = $sn
                source = $sn
                platforms = @("windows", "linux")
                targets = @("cursor", "codex", "antigravity")
            }
        }
        $manifest = [ordered]@{
            version = 1
            supported_platforms = @("windows", "linux")
            source_root = "."
            native_clients = [ordered]@{}
            clients = [ordered]@{
                cursor = [ordered]@{
                    root = $cursorSkillsDir
                    enabled_by_default = $true
                    windows_link_type = "junction"
                    unix_link_type = "symlink"
                }
                codex = [ordered]@{
                    root = $codexSkillsDir
                    enabled_by_default = $true
                    windows_link_type = "junction"
                    unix_link_type = "symlink"
                }
                antigravity = [ordered]@{
                    root = $agySkillsJsonPath
                    enabled_by_default = $true
                    windows_link_type = "antigravity_skills_json"
                    unix_link_type = "antigravity_skills_json"
                }
            }
            managed_rules = @(
                [ordered]@{
                    name = "global-common"
                    source = "global/COMMON.md"
                    platforms = @("windows", "linux")
                    targets = @(
                        [ordered]@{
                            client = "cursor"
                            path = $cursorRulePath
                            mode = "cursor_mdc"
                        },
                        [ordered]@{
                            client = "codex"
                            path = $codexRulePath
                            mode = "managed_block"
                        },
                        [ordered]@{
                            client = "antigravity"
                            path = $agyRulePath
                            mode = "managed_include"
                            include_line = $agyIncludeLine
                        }
                    )
                }
            )
            skills = $skillEntries
            aliases = @()
        }
        Write-Utf8 (Join-Path $tempRepo "skills.manifest.json") (($manifest | ConvertTo-Json -Depth 10) + "`n")
    }

    Invoke-Git $tempRepo @("init") | Out-Null
    Invoke-Git $tempRepo @("config", "user.email", "test@example.com") | Out-Null
    Invoke-Git $tempRepo @("config", "user.name", "Test Runner") | Out-Null

    Write-Utf8 (Join-Path $tempRepo ".gitignore") "sync.local.json`n"
    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common A`n`n$cjkRuleA`n"
    Write-Utf8 (Join-Path $tempRepo "demo-skill\SKILL.md") "---`nname: demo-skill`ndescription: demo A`n---`nbody A`n"
    Write-Utf8 (Join-Path $tempRepo "optional-skill\SKILL.md") "---`nname: optional-skill`ndescription: optional A`n---`nopt A`n"
    Write-IsolatedManifest -SkillNames @("demo-skill", "optional-skill")

    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit A") | Out-Null
    $shaA = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortA = $shaA.Substring(0, 12)

    # Untracked local override in source repo disables optional-skill.
    $localConfigPath = Join-Path $tempRepo "sync.local.json"
    Write-Utf8 $localConfigPath (@{
        machine_id = "isolated-test-host"
        clients = @{
            cursor = @{ enabled = $true }
            codex = @{ enabled = $true }
            antigravity = @{ enabled = $true }
        }
        skills = @{
            "optional-skill" = @{ enabled = $false }
        }
    } | ConvertTo-Json -Depth 6)

    # -------------------------------------------------------------------------
    # Case 1: Fail-closed when LinkPath is a real directory (not a reparse point)
    # -------------------------------------------------------------------------
    $sentinelFile = Join-Path $linkPath "keep.txt"
    Write-Utf8 $sentinelFile "do not delete"
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaA,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "real directory at LinkPath must fail-closed: $($res.Output)"
    Assert-True ((Test-Path -LiteralPath $sentinelFile -PathType Leaf) -and
        ([System.IO.File]::ReadAllText($sentinelFile) -eq "do not delete")) "real directory content must remain untouched"
    Assert-True (-not (Test-Path -LiteralPath $runtimeRoot)) "fail-closed preflight must not create runtime snapshots"
    Remove-Item -LiteralPath $linkPath -Recurse -Force

    # -------------------------------------------------------------------------
    # Case 2: Invalid TargetHead fails cleanly with no side effects
    # -------------------------------------------------------------------------
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "invalid TargetHead must fail"
    Assert-True (-not (Test-Path -LiteralPath $runtimeRoot)) "invalid TargetHead must not create RuntimeRoot"

    # -------------------------------------------------------------------------
    # Case 3: DryRun makes zero disk modifications
    # -------------------------------------------------------------------------
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaA,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-DryRun"
    )
    Assert-True ($res.ExitCode -eq 0) "DryRun should succeed: $($res.Output)"
    Assert-True (-not (Test-Path -LiteralPath $runtimeRoot)) "DryRun must not create RuntimeRoot"
    Assert-True (-not (Test-Path -LiteralPath $linkPath)) "DryRun must not create LinkPath"
    Assert-True (-not (Test-Path -LiteralPath $clientsRoot)) "DryRun must not create client files"

    # -------------------------------------------------------------------------
    # Case 4: Deploy commit A via env CODEX_TASKBOARD_DEPLOY_TARGET_HEAD,
    #         in-place migrate legacy source path in skills.json, preserve 3rd party,
    #         apply external sync.local.json override, verify read-only & Doctor.
    # -------------------------------------------------------------------------
    $initialSkillsJson = [ordered]@{
        inherits = @([ordered]@{ path = "/other/base-skills.json" })
        entries = @(
            [ordered]@{ path = "/other/team-skills" },
            [ordered]@{
                path = $tempRepo.Replace("\", "/")
                include_only = @("demo-skill", "optional-skill")
            }
        )
    }
    Write-Utf8 $agySkillsJsonPath (($initialSkillsJson | ConvertTo-Json -Depth 6) + "`n")

    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    ) -EnvOverrides @{
        CODEX_TASKBOARD_DEPLOY_TARGET_HEAD = $shaA
    }
    Assert-True ($res.ExitCode -eq 0) "deploy commit A via env should succeed: $($res.Output)"

    $releaseA = Join-Path $runtimeRoot "releases\$shortA"
    Assert-True (Test-Path -LiteralPath $releaseA -PathType Container) "release A directory must exist"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseA ".git"))) "release A must not contain .git"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseA "sync.local.json"))) "release A must not contain untracked sync.local.json"

    $metaAPath = Join-Path $releaseA ".deploy-meta.json"
    Assert-True (Test-Path -LiteralPath $metaAPath -PathType Leaf) ".deploy-meta.json must exist in release A"
    $metaA = [System.IO.File]::ReadAllText($metaAPath) | ConvertFrom-Json
    Assert-True ($metaA.commit -eq $shaA) "meta commit must match shaA"
    Assert-True ($metaA.shortCommit -eq $shortA) "meta shortCommit must match shortA"
    Assert-True (Test-SamePath ([string]$metaA.sourceRepo) $tempRepo) "meta sourceRepo must match tempRepo"
    Assert-True ([bool]$metaA.deployedAt) "meta deployedAt must be set"

    $commonAAttr = [System.IO.File]::GetAttributes((Join-Path $releaseA "global\COMMON.md"))
    $skillAAttr = [System.IO.File]::GetAttributes((Join-Path $releaseA "demo-skill\SKILL.md"))
    $metaAAttr = [System.IO.File]::GetAttributes($metaAPath)
    Assert-True ([bool]($commonAAttr -band [System.IO.FileAttributes]::ReadOnly)) "COMMON.md in snapshot must be ReadOnly"
    Assert-True ([bool]($skillAAttr -band [System.IO.FileAttributes]::ReadOnly)) "SKILL.md in snapshot must be ReadOnly"
    Assert-True ([bool]($metaAAttr -band [System.IO.FileAttributes]::ReadOnly)) ".deploy-meta.json in snapshot must be ReadOnly"

    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseA) "LinkPath junction must point to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Cursor demo-skill junction must point to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Codex demo-skill junction must point to release A"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $cursorSkillsDir "optional-skill"))) "external sync.local.json override must disable optional-skill for Cursor"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $codexSkillsDir "optional-skill"))) "external sync.local.json override must disable optional-skill for Codex"

    Assert-True (([System.IO.File]::ReadAllText($cursorRulePath)).Contains($cjkRuleA)) "Cursor rule must reflect commit A COMMON.md"
    Assert-True (([System.IO.File]::ReadAllText($codexRulePath)).Contains($cjkRuleA)) "Codex rule must reflect commit A COMMON.md"
    Assert-True (([System.IO.File]::ReadAllText($agyRulePath)).Contains($agyIncludeLine)) "Antigravity rule must contain managed_include line"

    $skillsJsonA = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True (@($skillsJsonA.inherits).Count -eq 1) "skills.json must preserve top-level inherits"
    Assert-True (@($skillsJsonA.entries).Count -eq 2) "skills.json must replace legacy entry in-place without duplication"
    Assert-True ([string]$skillsJsonA.entries[0].path -eq "/other/team-skills") "third-party skills.json entry must remain intact in position 0"
    Assert-True ([string]$skillsJsonA.entries[1].path -ceq ($releaseA.Replace("\", "/"))) "repo skills.json entry must update in-place to release A"
    Assert-True ((@($skillsJsonA.entries[1].include_only) -join ",") -eq "demo-skill") "skills.json include_only must respect external sync.local.json override"

    # Doctor on snapshot A must pass cleanly without needing -LegacySourcePaths.
    $res = Invoke-Script -ScriptPath (Join-Path $releaseA "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Doctor",
        "-Scope", "All",
        "-LocalConfigPath", $localConfigPath
    )
    Assert-True ($res.ExitCode -eq 0) "Doctor on snapshot A must pass: $($res.Output)"

    # -------------------------------------------------------------------------
    # Case 5: Idempotent re-deploy of commit A preserves snapshot metadata/mtime
    # -------------------------------------------------------------------------
    $metaADeployedAt = [string]$metaA.deployedAt
    $metaAMtime = (Get-Item -LiteralPath $metaAPath).LastWriteTimeUtc
    Start-Sleep -Milliseconds 100
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaA,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -eq 0) "idempotent re-deploy of A must succeed: $($res.Output)"
    $metaAAfter = [System.IO.File]::ReadAllText($metaAPath) | ConvertFrom-Json
    Assert-True ([string]$metaAAfter.deployedAt -eq $metaADeployedAt) "idempotent re-deploy must reuse release A without rewriting metadata"
    Assert-True ((Get-Item -LiteralPath $metaAPath).LastWriteTimeUtc -eq $metaAMtime) "idempotent re-deploy must not touch release A mtime"

    # -------------------------------------------------------------------------
    # Case 6: Deploy commit B (-TargetHead takes precedence over env), verify
    #         in-place release A -> B replacement in skills.json and all clients
    # -------------------------------------------------------------------------
    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common B`n`n$cjkRuleB`n"
    Write-Utf8 (Join-Path $tempRepo "second-skill\SKILL.md") "---`nname: second-skill`ndescription: second B`n---`nbody B`n"
    Write-IsolatedManifest -SkillNames @("demo-skill", "optional-skill", "second-skill")
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit B") | Out-Null
    $shaB = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortB = $shaB.Substring(0, 12)
    $releaseB = Join-Path $runtimeRoot "releases\$shortB"

    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaB,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    ) -EnvOverrides @{
        CODEX_TASKBOARD_DEPLOY_TARGET_HEAD = $shaA
    }
    Assert-True ($res.ExitCode -eq 0) "deploy commit B should succeed: $($res.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseB) "LinkPath must switch to release B"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "demo-skill")) (Join-Path $releaseB "demo-skill")) "Cursor demo-skill must point to release B"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "second-skill")) (Join-Path $releaseB "second-skill")) "Cursor second-skill must point to release B"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "second-skill")) (Join-Path $releaseB "second-skill")) "Codex second-skill must point to release B"
    Assert-True (([System.IO.File]::ReadAllText($cursorRulePath)).Contains($cjkRuleB)) "Cursor rule must update to commit B"
    Assert-True (([System.IO.File]::ReadAllText($codexRulePath)).Contains($cjkRuleB)) "Codex rule must update to commit B"

    $skillsJsonB = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True (@($skillsJsonB.entries).Count -eq 2) "skills.json must still have exactly 2 entries after A -> B"
    Assert-True ([string]$skillsJsonB.entries[0].path -eq "/other/team-skills") "third-party entry must survive A -> B"
    Assert-True ([string]$skillsJsonB.entries[1].path -ceq ($releaseB.Replace("\", "/"))) "repo entry must replace release A -> release B in-place"
    Assert-True ((@($skillsJsonB.entries[1].include_only) -join ",") -eq "demo-skill,second-skill") "skills.json include_only must update to commit B skills"

    $res = Invoke-Script -ScriptPath (Join-Path $releaseB "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Doctor",
        "-Scope", "All",
        "-LocalConfigPath", $localConfigPath
    )
    Assert-True ($res.ExitCode -eq 0) "Doctor on snapshot B must pass: $($res.Output)"

    # -------------------------------------------------------------------------
    # Case 7: Rollback to commit A (reuses snapshot A, switches all clients back)
    # -------------------------------------------------------------------------
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaA,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -eq 0) "rollback to commit A should succeed: $($res.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseA) "LinkPath must switch back to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Cursor demo-skill must roll back to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Codex demo-skill must roll back to release A"
    Assert-True (([System.IO.File]::ReadAllText($cursorRulePath)).Contains($cjkRuleA)) "Cursor rule must roll back to commit A"
    Assert-True (([System.IO.File]::ReadAllText($codexRulePath)).Contains($cjkRuleA)) "Codex rule must roll back to commit A"

    $skillsJsonRollback = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True (@($skillsJsonRollback.entries).Count -eq 2) "skills.json must still have exactly 2 entries after rollback"
    Assert-True ([string]$skillsJsonRollback.entries[0].path -eq "/other/team-skills") "third-party entry must survive rollback"
    Assert-True ([string]$skillsJsonRollback.entries[1].path -ceq ($releaseA.Replace("\", "/"))) "repo entry must roll back to release A in-place"
    Assert-True ((@($skillsJsonRollback.entries[1].include_only) -join ",") -eq "demo-skill") "skills.json include_only must roll back to commit A skills"

    $res = Invoke-Script -ScriptPath (Join-Path $releaseA "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Doctor",
        "-Scope", "All",
        "-LocalConfigPath", $localConfigPath
    )
    Assert-True ($res.ExitCode -eq 0) "Doctor on rolled-back snapshot A must pass: $($res.Output)"

    # -------------------------------------------------------------------------
    # Case 8: Duplicate repo entries & malformed JSON in skills.json fail-closed
    # -------------------------------------------------------------------------
    $dupSkillsJson = [ordered]@{
        entries = @(
            [ordered]@{ path = "/other/team-skills" },
            [ordered]@{ path = $releaseA.Replace("\", "/"); include_only = @("demo-skill") },
            [ordered]@{ path = $releaseB.Replace("\", "/"); include_only = @("demo-skill") }
        )
    }
    Write-Utf8 $agySkillsJsonPath (($dupSkillsJson | ConvertTo-Json -Depth 6) + "`n")
    $dupHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash

    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaB,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "duplicate release entries in skills.json must fail-closed"
    Assert-True ($res.Output.Contains("CONFLICT")) "duplicate release entries must report CONFLICT"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash -eq $dupHash) "duplicate skills.json must not be overwritten"

    # Also verify legacy + release duplicate triggers conflict.
    $dupLegacyJson = [ordered]@{
        entries = @(
            [ordered]@{ path = $tempRepo.Replace("\", "/"); include_only = @("demo-skill") },
            [ordered]@{ path = $releaseA.Replace("\", "/"); include_only = @("demo-skill") }
        )
    }
    Write-Utf8 $agySkillsJsonPath (($dupLegacyJson | ConvertTo-Json -Depth 6) + "`n")
    $dupLegacyHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaB,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "duplicate legacy + release entries in skills.json must fail-closed"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash -eq $dupLegacyHash) "duplicate legacy + release skills.json must not be overwritten"

    # Also verify malformed JSON in skills.json fails closed without overwriting.
    Write-Utf8 $agySkillsJsonPath "{ broken json"
    $malformedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaB,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "malformed skills.json must fail-closed during deploy"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash -eq $malformedHash) "malformed skills.json must not be overwritten during deploy"

    # Explicit non-existent LocalConfigPath must fail-closed.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaB,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-LocalConfigPath", (Join-Path $tempRoot "missing-local.json")
    )
    Assert-True ($res.ExitCode -ne 0) "explicit missing LocalConfigPath must fail-closed"

    # Restore clean skills.json pointing to release B before cleanup tests.
    $cleanSkillsJson = [ordered]@{
        entries = @(
            [ordered]@{ path = "/other/team-skills" },
            [ordered]@{ path = $releaseB.Replace("\", "/"); include_only = @("demo-skill", "second-skill") }
        )
    }
    Write-Utf8 $agySkillsJsonPath (($cleanSkillsJson | ConvertTo-Json -Depth 6) + "`n")

    # -------------------------------------------------------------------------
    # Case 9: KeepReleases pruning, active release protection, locked file warning
    # -------------------------------------------------------------------------
    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common C`n`n- Rule C`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit C") | Out-Null
    $shaC = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortC = $shaC.Substring(0, 12)
    $releaseC = Join-Path $runtimeRoot "releases\$shortC"

    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common D`n`n- Rule D`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit D") | Out-Null
    $shaD = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortD = $shaD.Substring(0, 12)
    $releaseD = Join-Path $runtimeRoot "releases\$shortD"

    # Currently releases A and B exist. Deploy C with KeepReleases=2 -> should remove read-only A.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaC,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "2"
    )
    Assert-True ($res.ExitCode -eq 0) "deploy C with KeepReleases=2 should succeed: $($res.Output)"
    Assert-True (-not (Test-Path -LiteralPath $releaseA)) "oldest read-only release A must be pruned when exceeding KeepReleases=2"
    Assert-True (Test-Path -LiteralPath $releaseB -PathType Container) "release B must be retained"
    Assert-True (Test-Path -LiteralPath $releaseC -PathType Container) "release C must be retained"

    # Deploy D with KeepReleases=2 -> should remove B, keep C and D.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaD,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "2"
    )
    Assert-True ($res.ExitCode -eq 0) "deploy D with KeepReleases=2 should succeed: $($res.Output)"
    Assert-True (-not (Test-Path -LiteralPath $releaseB)) "release B must be pruned after deploying D"
    Assert-True (Test-Path -LiteralPath $releaseC -PathType Container) "release C must be retained"
    Assert-True (Test-Path -LiteralPath $releaseD -PathType Container) "release D must be retained"

    # Rollback to older C with KeepReleases=1 -> active release C must NEVER be pruned even though D is newer.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaC,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "1"
    )
    Assert-True ($res.ExitCode -eq 0) "rollback to C with KeepReleases=1 should succeed: $($res.Output)"
    Assert-True (Test-Path -LiteralPath $releaseC -PathType Container) "active release C must NEVER be pruned"
    Assert-True (Test-Path -LiteralPath $releaseD -PathType Container) "newest release D must remain within KeepReleases=1"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseC) "LinkPath must point to active release C"

    # Locked file in oldest release C: deploying new commit E with KeepReleases=1 must warn, NOT fail.
    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common E`n`n- Rule E`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit E") | Out-Null
    $shaE = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortE = $shaE.Substring(0, 12)
    $releaseE = Join-Path $runtimeRoot "releases\$shortE"

    $lockedFile = Join-Path $releaseC "global\COMMON.md"
    $lockStream = [System.IO.File]::Open($lockedFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaE,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "1"
    )
    $lockStream.Dispose()
    $lockStream = $null

    Assert-True ($res.ExitCode -eq 0) "locked old release cleanup failure must only warn and not fail deploy: $($res.Output)"
    Assert-True ($res.Output.Contains("WARNING:") -or $res.Output.Contains("Failed to remove old release")) "locked old release should emit a warning"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseE) "LinkPath must still switch to release E"
    Assert-True (-not (Test-Path -LiteralPath $releaseD)) "unlocked old release D should still be cleaned up"

    # DryRun with existing releases must preview cleanup without deleting anything.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaE,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "1",
        "-DryRun"
    )
    Assert-True ($res.ExitCode -eq 0) "DryRun on existing releases should succeed: $($res.Output)"
    Assert-True (Test-Path -LiteralPath $releaseC -PathType Container) "DryRun must not delete old release C"
    Assert-True (Test-Path -LiteralPath $releaseE -PathType Container) "DryRun must keep active release E"

    # -------------------------------------------------------------------------
    # Case 10: -SkipSync switches snapshot and LinkPath without touching clients
    # -------------------------------------------------------------------------
    Write-Utf8 (Join-Path $tempRepo "global\COMMON.md") "# Common F`n`n- Rule F`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit F") | Out-Null
    $shaF = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortF = $shaF.Substring(0, 12)
    $releaseF = Join-Path $runtimeRoot "releases\$shortF"

    $skillsJsonBeforeSkip = (Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash
    $cursorRuleBeforeSkip = (Get-FileHash -Algorithm SHA256 -LiteralPath $cursorRulePath).Hash
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-SkipSync"
    )
    Assert-True ($res.ExitCode -eq 0) "deploy HEAD with -SkipSync should succeed: $($res.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseF) "default git HEAD deploy with -SkipSync must switch LinkPath to release F"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash -eq $skillsJsonBeforeSkip) "-SkipSync must not modify skills.json"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $cursorRulePath).Hash -eq $cursorRuleBeforeSkip) "-SkipSync must not modify Cursor rule"

    Write-Host "PASS: $testCount assertions ($psExe $($PSVersionTable.PSVersion))"
} finally {
    if ($null -ne $lockStream) {
        $lockStream.Dispose()
    }
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($tempRoot)
    if ($resolvedTempRoot.StartsWith($tempBase, [System.StringComparison]::OrdinalIgnoreCase) -and
        [System.IO.Path]::GetFileName($resolvedTempRoot).StartsWith("claude-skills-deploy-test-")) {
        Remove-TreeSafe -RootDir $resolvedTempRoot
    }
}
