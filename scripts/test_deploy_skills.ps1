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
    $cursorRulePath = Join-Path $clientsRoot "cursor\rules\claude-skills-ethos.mdc"
    $legacyCursorRulePath = Join-Path $clientsRoot "cursor\rules\claude-skills-common.mdc"
    $codexSkillsDir = Join-Path $clientsRoot "codex\skills"
    $codexRulePath = Join-Path $clientsRoot "codex\AGENTS.md"
    $agyRulesDir = Join-Path $clientsRoot "antigravity\config\rules"
    $agyShard1Path = Join-Path $agyRulesDir "claude-skills-ethos-01.md"
    $legacyAgyRulePath = Join-Path $clientsRoot "antigravity\AGENTS.md"
    $agySkillsJsonPath = Join-Path $clientsRoot "antigravity\config\skills.json"

    $cjkRuleA = "- " + [char]0x7248 + [char]0x672C + "A" + [char]0x89C4 + [char]0x5219
    $cjkRuleB = "- " + [char]0x7248 + [char]0x672C + "B" + [char]0x65B0 + [char]0x89C4 + [char]0x5219

    # Initialize isolated Git repository with real deploy/sync scripts and isolated manifest.
    New-Item -ItemType Directory -Path (Join-Path $tempRepo "scripts") -Force | Out-Null
    Copy-Item -LiteralPath $sourceDeployScript -Destination (Join-Path $tempRepo "scripts\deploy_skills.ps1")
    Copy-Item -LiteralPath (Join-Path $repoScriptsDir "local_skill_handoff.ps1") -Destination (Join-Path $tempRepo "scripts")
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
            local_rule_targets = @(
                @{client="claude"; mode="managed_block"; path=(Join-Path $clientsRoot "claude\CLAUDE.md")},
                @{client="codex"; mode="managed_block"; path=$codexRulePath},
                @{client="cursor"; mode="cursor_mdc"; path=(Join-Path $clientsRoot "cursor\rules\claude-skills-local-{name}.mdc")},
                @{client="antigravity"; mode="antigravity_rules_dir"; path=$agyRulesDir}
            )
            managed_rules = @(
                [ordered]@{
                    name = "global-ethos"
                    legacy_names = @("global-common")
                    source = "global/ETHOS.md"
                    platforms = @("windows", "linux")
                    targets = @(
                        [ordered]@{
                            client = "cursor"
                            path = $cursorRulePath
                            legacy_paths = @($legacyCursorRulePath)
                            mode = "cursor_mdc"
                        },
                        [ordered]@{
                            client = "codex"
                            path = $codexRulePath
                            mode = "managed_block"
                        },
                        [ordered]@{
                            client = "antigravity"
                            path = $agyRulesDir
                            file_prefix = "claude-skills-ethos"
                            max_shard_bytes = 18000
                            legacy_block_paths = @($legacyAgyRulePath)
                            mode = "antigravity_rules_dir"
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
    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos A`n`n$cjkRuleA`n"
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
    # Seed legacy global-common rule artifacts to verify deploy_skills upgrades/decouples them with zero residue.
    Write-Utf8 $legacyCursorRulePath "---`nalwaysApply: true`n---`n<!-- BEGIN claude_skills:global-common -->`nold common`n<!-- END claude_skills:global-common -->`n"
    Write-Utf8 $codexRulePath "local codex header`n`n<!-- BEGIN claude_skills:global-common -->`nold common`n<!-- END claude_skills:global-common -->`n"
    Write-Utf8 $legacyAgyRulePath "local agy header`n`n<!-- BEGIN claude_skills:global-common -->`n@[Global Common Rules](~/.claude/skills/global/COMMON.md)`n<!-- END claude_skills:global-common -->`n"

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
    Assert-True ($null -eq $metaA.localSkillsHash) "meta localSkillsHash must be null when no local_skills active"
    Assert-True (@($metaA.localSkills).Count -eq 0) "meta localSkills must be empty array when no local_skills active"
    Assert-True (Test-SamePath ([string]$metaA.sourceRepo) $tempRepo) "meta sourceRepo must match tempRepo"
    Assert-True ([bool]$metaA.deployedAt) "meta deployedAt must be set"

    $ethosAAttr = [System.IO.File]::GetAttributes((Join-Path $releaseA "global\ETHOS.md"))
    $skillAAttr = [System.IO.File]::GetAttributes((Join-Path $releaseA "demo-skill\SKILL.md"))
    $metaAAttr = [System.IO.File]::GetAttributes($metaAPath)
    Assert-True ([bool]($ethosAAttr -band [System.IO.FileAttributes]::ReadOnly)) "ETHOS.md in snapshot must be ReadOnly"
    Assert-True ([bool]($skillAAttr -band [System.IO.FileAttributes]::ReadOnly)) "SKILL.md in snapshot must be ReadOnly"
    Assert-True ([bool]($metaAAttr -band [System.IO.FileAttributes]::ReadOnly)) ".deploy-meta.json in snapshot must be ReadOnly"

    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseA) "LinkPath junction must point to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Cursor demo-skill junction must point to release A"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "demo-skill")) (Join-Path $releaseA "demo-skill")) "Codex demo-skill junction must point to release A"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $cursorSkillsDir "optional-skill"))) "external sync.local.json override must disable optional-skill for Cursor"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $codexSkillsDir "optional-skill"))) "external sync.local.json override must disable optional-skill for Codex"

    Assert-True (-not (Test-Path -LiteralPath $legacyCursorRulePath)) "deploy_skills must clean legacy managed claude-skills-common.mdc"
    $codexTextA = [System.IO.File]::ReadAllText($codexRulePath)
    $legacyAgyTextA = [System.IO.File]::ReadAllText($legacyAgyRulePath)
    $agyShardTextA = [System.IO.File]::ReadAllText($agyShard1Path)
    Assert-True (([System.IO.File]::ReadAllText($cursorRulePath)).Contains($cjkRuleA)) "Cursor rule must reflect commit A ETHOS.md"
    Assert-True ($codexTextA.Contains($cjkRuleA) -and $codexTextA.Contains("local codex header") -and (-not $codexTextA.Contains("global-common"))) "Codex rule must upgrade global-common -> global-ethos in-place preserving local header"
    Assert-True ($legacyAgyTextA.Contains("local agy header") -and (-not $legacyAgyTextA.Contains("claude_skills:"))) "Antigravity legacy AGENTS.md must have managed block stripped while preserving local header"
    Assert-True ($agyShardTextA.Contains("trigger: always_on") -and $agyShardTextA.Contains($cjkRuleA)) "Antigravity modular rule shard must contain always_on frontmatter and commit A ETHOS.md"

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
    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos B`n`n$cjkRuleB`n"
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
    Assert-True (([System.IO.File]::ReadAllText($agyShard1Path)).Contains($cjkRuleB)) "Antigravity modular rule shard must update to commit B"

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
    Assert-True (([System.IO.File]::ReadAllText($agyShard1Path)).Contains($cjkRuleA)) "Antigravity modular rule shard must roll back to commit A"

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
    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos C`n`n- Rule C`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit C") | Out-Null
    $shaC = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortC = $shaC.Substring(0, 12)
    $releaseC = Join-Path $runtimeRoot "releases\$shortC"

    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos D`n`n- Rule D`n"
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
    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos E`n`n- Rule E`n"
    Invoke-Git $tempRepo @("add", ".") | Out-Null
    Invoke-Git $tempRepo @("commit", "-m", "commit E") | Out-Null
    $shaE = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $shortE = $shaE.Substring(0, 12)
    $releaseE = Join-Path $runtimeRoot "releases\$shortE"

    $lockedFile = Join-Path $releaseC "global\ETHOS.md"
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
    Write-Utf8 (Join-Path $tempRepo "global\ETHOS.md") "# Ethos F`n`n- Rule F`n"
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

    # -------------------------------------------------------------------------
    # Case 11: Out-of-repo <RuntimeRoot>/sync.local.json precedence, local_skills
    #          real read-only overlay, exclusion of __pycache__/*.pyc/.git/.DS_Store/Thumbs.db,
    #          deterministic v1 SHA-256 hash (cross-checked with independent implementation),
    #          Antigravity <12hex> -> <12hex>-<8hex> in-place replacement,
    #          Cursor/Codex legacy manual junction repair, and no-arg Doctor via junction.
    # -------------------------------------------------------------------------
    function Compute-ExpectedV1Hash {
        param([object[]]$Skills)

        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $nl = $utf8.GetBytes("`n")
        $sha = [System.Security.Cryptography.IncrementalHash]::CreateHash([System.Security.Cryptography.HashAlgorithmName]::SHA256)
        try {
            $sortedSkills = New-Object "System.Collections.Generic.SortedDictionary[string, object]" ([System.StringComparer]::Ordinal)
            foreach ($s in $Skills) {
                $sortedSkills[[string]$s.Name] = $s
            }
            foreach ($s in $sortedSkills.Values) {
                $sortedFiles = New-Object "System.Collections.Generic.SortedDictionary[string, string]" ([System.StringComparer]::Ordinal)
                foreach ($rel in $s.Files.Keys) {
                    $sortedFiles[[string]$rel] = [string]$s.Files[$rel]
                }
                foreach ($kv in $sortedFiles.GetEnumerator()) {
                    $fileBytes = [System.IO.File]::ReadAllBytes($kv.Value)
                    $hdr = "$($s.Name)`0$($kv.Key)`0$($fileBytes.Length)`0"
                    $sha.AppendData($utf8.GetBytes($hdr))
                    if ($fileBytes.Length -gt 0) {
                        $sha.AppendData($fileBytes)
                    }
                    $sha.AppendData($nl)
                }
            }
            return ([System.BitConverter]::ToString($sha.GetHashAndReset()) -replace "-", "").ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
    }

    # First ensure commit F (without local_skills) is synced cleanly so skills.json holds <shortF>.
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "5"
    )
    Assert-True ($res.ExitCode -eq 0) "sync commit F before local_skills upgrade should succeed: $($res.Output)"
    $skillsJsonBeforeLocal = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True ([string]$skillsJsonBeforeLocal.entries[1].path -ceq ($releaseF.Replace("\", "/"))) "skills.json must point to plain <12hex> release F before upgrade"

    $localSkillsRoot = Join-Path $tempRoot "local-skills"
    $vaultOpsDir = Join-Path $localSkillsRoot "vault-ops"
    $alphaOpsDir = Join-Path $localSkillsRoot "alpha-ops"
    $disabledLocalDir = Join-Path $localSkillsRoot "disabled-local"
    $overrideDisabledDir = Join-Path $localSkillsRoot "override-disabled-local"

    $cjkLocalBody = "# " + [char]0x79C1 + [char]0x6709 + [char]0x6280 + [char]0x80FD + "`n"
    Write-Utf8 (Join-Path $vaultOpsDir "SKILL.md") ("---`nname: vault-ops`ndescription: vault`n---`n" + $cjkLocalBody)
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\vault_ops.py") "print('vault v1')`n"
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\Zebra.txt") "uppercase Z sorts before lowercase a in Ordinal`n"
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\apple.txt") "lowercase a`n"
    # Excluded artifacts that must be ignored for both hash and snapshot copy
    Write-Utf8 (Join-Path $vaultOpsDir "__pycache__\mod.cpython-312.pyc") "bytecode1"
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\__pycache__\helper.pyc") "bytecode2"
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\legacy.pyo") "bytecode3"
    Write-Utf8 (Join-Path $vaultOpsDir ".git\HEAD") "ref: refs/heads/main`n"
    Write-Utf8 (Join-Path $vaultOpsDir ".DS_Store") "mac-meta"
    Write-Utf8 (Join-Path $vaultOpsDir "Thumbs.db") "win-thumb"

    Write-Utf8 (Join-Path $alphaOpsDir "SKILL.md") "---`nname: alpha-ops`ndescription: alpha`n---`nalpha body`n"
    Write-Utf8 (Join-Path $alphaOpsDir "empty.txt") ""

    Write-Utf8 (Join-Path $disabledLocalDir "SKILL.md") "---`nname: disabled-local`ndescription: off`n---`n"
    Write-Utf8 (Join-Path $overrideDisabledDir "SKILL.md") "---`nname: override-disabled-local`ndescription: off2`n---`n"

    # Pre-create legacy manual junctions pointing directly to writable local skill dir
    New-Item -ItemType Junction -Path (Join-Path $cursorSkillsDir "vault-ops") -Target $vaultOpsDir | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $codexSkillsDir "vault-ops") -Target $vaultOpsDir | Out-Null

    # Place sync.local.json inside <RuntimeRoot> (must take precedence over <RepoRoot>/sync.local.json!)
    $runtimeLocalConfigPath = Join-Path $runtimeRoot "sync.local.json"
    $factsPath = Join-Path $runtimeRoot "local-rules\facts.md"
    Write-Utf8 $factsPath "synthetic rule version one"
    Write-Utf8 $runtimeLocalConfigPath (@{
        local_rules = @(@{name="facts"; source="local-rules/facts.md"})
        machine_id = "runtime-local-host"
        clients = @{
            cursor = @{ enabled = $true }
            codex = @{ enabled = $true }
            antigravity = @{ enabled = $true }
        }
        skills = @{
            "optional-skill" = @{ enabled = $false }
            "override-disabled-local" = @{ enabled = $false }
        }
        local_skills = @(
            [ordered]@{
                name = "vault-ops"
                source = "..\local-skills\vault-ops"
                platforms = @("windows", "linux")
                targets = @("cursor", "codex", "antigravity")
                enabled = $true
            },
            [ordered]@{
                name = "alpha-ops"
                source = $alphaOpsDir
            },
            [ordered]@{
                name = "linux-only-local"
                source = "/nonexistent/linux-only"
                platforms = @("linux")
            },
            [ordered]@{
                name = "disabled-local"
                source = $disabledLocalDir
                enabled = $false
            },
            [ordered]@{
                name = "override-disabled-local"
                source = $overrideDisabledDir
                enabled = $true
            }
        )
    } | ConvertTo-Json -Depth 8)

    $expectedHash1 = Compute-ExpectedV1Hash -Skills @(
        [PSCustomObject]@{
            Name = "vault-ops"
            Files = @{
                "SKILL.md" = (Join-Path $vaultOpsDir "SKILL.md")
                "scripts/vault_ops.py" = (Join-Path $vaultOpsDir "scripts\vault_ops.py")
                "scripts/Zebra.txt" = (Join-Path $vaultOpsDir "scripts\Zebra.txt")
                "scripts/apple.txt" = (Join-Path $vaultOpsDir "scripts\apple.txt")
            }
        },
        [PSCustomObject]@{
            Name = "alpha-ops"
            Files = @{
                "SKILL.md" = (Join-Path $alphaOpsDir "SKILL.md")
                "empty.txt" = (Join-Path $alphaOpsDir "empty.txt")
            }
        }
    )

    # Cross-check v1 hash against Node.js if node is installed in PATH (via temp files for PS 5.1 arg-quoting safety)
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if ($null -ne $nodeCmd) {
        $nodeCheckScriptPath = Join-Path $tempRoot "check-v1-hash.cjs"
        $nodePayloadPath = Join-Path $tempRoot "check-v1-payload.json"
        $nodeCheckScript = @'
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const skills = JSON.parse(fs.readFileSync(process.argv[2], "utf8")).sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
const skipExact = new Set(["__pycache__", ".git", ".ds_store", "thumbs.db"]);
function shouldSkip(seg) {
  const low = seg.toLowerCase();
  return skipExact.has(low) || low.endsWith(".pyc") || low.endsWith(".pyo");
}
function walk(dir, prefix = "") {
  const out = [];
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (shouldSkip(ent.name)) continue;
    const rel = prefix ? `${prefix}/${ent.name}` : ent.name;
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) out.push(...walk(full, rel));
    else if (ent.isFile()) out.push({ rel, full });
  }
  out.sort((a, b) => (a.rel < b.rel ? -1 : a.rel > b.rel ? 1 : 0));
  return out;
}
const h = crypto.createHash("sha256");
for (const s of skills) {
  for (const f of walk(s.dir)) {
    const buf = fs.readFileSync(f.full);
    h.update(Buffer.from(`${s.name}\0${f.rel}\0${buf.length}\0`, "utf8"));
    h.update(buf);
    h.update(Buffer.from("\n", "utf8"));
  }
}
process.stdout.write(h.digest("hex"));
'@
        Write-Utf8 $nodeCheckScriptPath $nodeCheckScript
        Write-Utf8 $nodePayloadPath (ConvertTo-Json -Compress @(
            @{ name = "vault-ops"; dir = $vaultOpsDir },
            @{ name = "alpha-ops"; dir = $alphaOpsDir }
        ))
        $nodeHash1 = (& node $nodeCheckScriptPath $nodePayloadPath).Trim()
        Assert-True ($nodeHash1 -ceq $expectedHash1) "PS reference hash must match independent Node.js v1 hash ($nodeHash1 vs $expectedHash1)"
    }

    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "5"
    )
    Assert-True ($res.ExitCode -eq 0) "deploy commit F with local_skills should succeed: $($res.Output)"
    Assert-True ($res.Output.Contains($runtimeLocalConfigPath)) "deploy must prefer <RuntimeRoot>/sync.local.json over <RepoRoot>/sync.local.json"

    $releaseIdLocal1 = "$shortF-$($expectedHash1.Substring(0, 8))"
    $releaseLocal1 = Join-Path $runtimeRoot "releases\$releaseIdLocal1"
    Assert-True (Test-Path -LiteralPath $releaseLocal1 -PathType Container) "release directory must use <12hex>-<8hex> name: $releaseLocal1"

    $metaLocal1Path = Join-Path $releaseLocal1 ".deploy-meta.json"
    $metaLocal1 = [System.IO.File]::ReadAllText($metaLocal1Path) | ConvertFrom-Json
    Assert-True ($metaLocal1.commit -eq $shaF) "local release meta commit must match shaF"
    Assert-True ($metaLocal1.localSkillsHash -ceq $expectedHash1) "local release meta localSkillsHash must match v1 SHA-256 contract"
    Assert-True ((@($metaLocal1.localSkills) -join ",") -ceq "alpha-ops,vault-ops") "meta localSkills must be Ordinal-sorted active names"

    $localRulePaths = @(
        (Join-Path $clientsRoot "claude\CLAUDE.md"),
        $codexRulePath,
        (Join-Path $clientsRoot "cursor\rules\claude-skills-local-facts.mdc"),
        (Join-Path $agyRulesDir "claude-skills-local-facts-01.md")
    )
    foreach ($path in $localRulePaths) {
        Assert-True ([IO.File]::ReadAllText($path).Contains("synthetic rule version one")) "deployed local rule in $path"
    }
    Assert-True (-not (Test-Path (Join-Path $releaseLocal1 "local-rules"))) "no private rules directory in the release"
    $leaks = Get-ChildItem -LiteralPath $releaseLocal1 -File -Force -Recurse | Select-String -SimpleMatch "synthetic rule version one"
    Assert-True ($null -eq $leaks) "private body must not enter the release or metadata"
    Write-Utf8 $factsPath "synthetic rule version two"
    $res = Invoke-Script -ScriptPath (Join-Path $linkPath "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Sync", "-Scope", "Rules"
    )
    Assert-True ($res.ExitCode -eq 0) "refresh through the active snapshot: $($res.Output)"
    foreach ($path in $localRulePaths) {
        Assert-True ([IO.File]::ReadAllText($path).Contains("synthetic rule version two")) "updated from outside snapshot: $path"
    }

    # Verify local skills are real read-only files (not junctions) and excluded files are absent
    $snapVaultDirItem = Get-Item -LiteralPath (Join-Path $releaseLocal1 "vault-ops") -Force
    Assert-True ($snapVaultDirItem.PSIsContainer -and -not ($snapVaultDirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) "snapshot vault-ops must be a real directory, not a junction"
    $snapVaultSkillAttr = [System.IO.File]::GetAttributes((Join-Path $releaseLocal1 "vault-ops\SKILL.md"))
    $snapVaultPyAttr = [System.IO.File]::GetAttributes((Join-Path $releaseLocal1 "vault-ops\scripts\vault_ops.py"))
    Assert-True ([bool]($snapVaultSkillAttr -band [System.IO.FileAttributes]::ReadOnly)) "snapshot vault-ops/SKILL.md must be ReadOnly"
    Assert-True ([bool]($snapVaultPyAttr -band [System.IO.FileAttributes]::ReadOnly)) "snapshot vault-ops/scripts/vault_ops.py must be ReadOnly"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\__pycache__"))) "snapshot must exclude __pycache__"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\scripts\__pycache__"))) "snapshot must exclude nested __pycache__"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\scripts\legacy.pyo"))) "snapshot must exclude *.pyo"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\.git"))) "snapshot must exclude .git"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\.DS_Store"))) "snapshot must exclude .DS_Store"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "vault-ops\Thumbs.db"))) "snapshot must exclude Thumbs.db"
    Assert-True (Test-Path -LiteralPath (Join-Path $releaseLocal1 "alpha-ops\empty.txt") -PathType Leaf) "snapshot must copy 0-byte regular files"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "disabled-local"))) "disabled local skill must not be copied"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "override-disabled-local"))) "skills.<name>.enabled=false local skill must not be copied"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $releaseLocal1 "linux-only-local"))) "other-platform local skill must not be copied"

    # Verify LinkPath, Cursor/Codex repaired junctions, and Antigravity single in-place entry
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseLocal1) "LinkPath must switch to <12hex>-<8hex> release"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "vault-ops")) (Join-Path $releaseLocal1 "vault-ops")) "Cursor legacy manual vault-ops junction must be repaired to snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "vault-ops")) (Join-Path $releaseLocal1 "vault-ops")) "Codex legacy manual vault-ops junction must be repaired to snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "alpha-ops")) (Join-Path $releaseLocal1 "alpha-ops")) "Cursor alpha-ops junction must point to snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "alpha-ops")) (Join-Path $releaseLocal1 "alpha-ops")) "Codex alpha-ops junction must point to snapshot"

    $skillsJsonLocal1 = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True (@($skillsJsonLocal1.entries).Count -eq 2) "skills.json must replace <12hex> with <12hex>-<8hex> in-place with zero duplication"
    Assert-True ([string]$skillsJsonLocal1.entries[0].path -eq "/other/team-skills") "third-party skills.json entry must survive local_skills upgrade"
    Assert-True ([string]$skillsJsonLocal1.entries[1].path -ceq ($releaseLocal1.Replace("\", "/"))) "skills.json repo entry path must update to <12hex>-<8hex>"
    Assert-True ((@($skillsJsonLocal1.entries[1].include_only) -join ",") -ceq "demo-skill,second-skill,alpha-ops,vault-ops") "skills.json include_only must include public + Ordinal-sorted local_skills"

    # Doctor WITHOUT -LocalConfigPath from snapshot directly AND through $linkPath junction
    $res = Invoke-Script -ScriptPath (Join-Path $releaseLocal1 "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Doctor",
        "-Scope", "All"
    )
    Assert-True ($res.ExitCode -eq 0) "Doctor from snapshot without -LocalConfigPath must auto-find <RuntimeRoot>/sync.local.json and pass: $($res.Output)"
    Assert-True ($res.Output.Contains($runtimeLocalConfigPath)) "Doctor output must report auto-discovered <RuntimeRoot>/sync.local.json"

    $res = Invoke-Script -ScriptPath (Join-Path $linkPath "scripts\sync_skills.ps1") -Arguments @(
        "-Command", "Doctor",
        "-Scope", "All"
    )
    Assert-True ($res.ExitCode -eq 0) "Doctor via LinkPath junction without -LocalConfigPath must resolve snapshot and pass: $($res.Output)"

    # -------------------------------------------------------------------------
    # Case 12: Idempotent reuse when unchanged or only excluded files change;
    #          new immutable snapshot on real local skill edit (same HEAD);
    #          KeepReleases prunes old <12hex> releases alongside <12hex>-<8hex>.
    # -------------------------------------------------------------------------
    $metaLocal1DeployedAt = [string]$metaLocal1.deployedAt
    $metaLocal1Mtime = (Get-Item -LiteralPath $metaLocal1Path).LastWriteTimeUtc
    Start-Sleep -Milliseconds 100
    # Touch only excluded artifacts -> must NOT change hash or recreate snapshot
    Write-Utf8 (Join-Path $vaultOpsDir "__pycache__\mod.cpython-312.pyc") "bytecode-modified"
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\fresh.pyc") "bytecode-new"
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "5"
    )
    Assert-True ($res.ExitCode -eq 0) "idempotent re-deploy after excluded file edits should succeed: $($res.Output)"
    $metaLocal1After = [System.IO.File]::ReadAllText($metaLocal1Path) | ConvertFrom-Json
    Assert-True ([string]$metaLocal1After.deployedAt -eq $metaLocal1DeployedAt) "idempotent re-deploy must reuse <12hex>-<8hex> snapshot"
    Assert-True ((Get-Item -LiteralPath $metaLocal1Path).LastWriteTimeUtc -eq $metaLocal1Mtime) "idempotent re-deploy must not modify snapshot mtime"

    # Edit a real local skill file under the SAME Git commit F -> triggers new immutable snapshot
    Write-Utf8 (Join-Path $vaultOpsDir "scripts\vault_ops.py") "print('vault v2')`n"
    $bundleFiles = @(
        [PSCustomObject]@{
            Name = "vault-ops"
            Files = @{
                "SKILL.md" = (Join-Path $vaultOpsDir "SKILL.md")
                "scripts/vault_ops.py" = (Join-Path $vaultOpsDir "scripts\vault_ops.py")
                "scripts/Zebra.txt" = (Join-Path $vaultOpsDir "scripts\Zebra.txt")
                "scripts/apple.txt" = (Join-Path $vaultOpsDir "scripts\apple.txt")
            }
        },
        [PSCustomObject]@{
            Name = "alpha-ops"
            Files = @{
                "SKILL.md" = (Join-Path $alphaOpsDir "SKILL.md")
                "empty.txt" = (Join-Path $alphaOpsDir "empty.txt")
            }
        }
    )
    $expectedHash2 = Compute-ExpectedV1Hash -Skills $bundleFiles
    Assert-True ($expectedHash2 -cne $expectedHash1) "editing local skill file must change v1 hash"

    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF,
        "-RuntimeRoot", $runtimeRoot,
        "-LinkPath", $linkPath,
        "-KeepReleases", "2"
    )
    Assert-True ($res.ExitCode -eq 0) "deploy commit F after local skill edit should succeed: $($res.Output)"
    $releaseIdLocal2 = "$shortF-$($expectedHash2.Substring(0, 8))"
    $releaseLocal2 = Join-Path $runtimeRoot "releases\$releaseIdLocal2"
    Assert-True (Test-Path -LiteralPath $releaseLocal2 -PathType Container) "edited local skill must create new immutable release directory"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseLocal2) "LinkPath must switch to new local_skills snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $cursorSkillsDir "vault-ops")) (Join-Path $releaseLocal2 "vault-ops")) "Cursor vault-ops must switch to new snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "vault-ops")) (Join-Path $releaseLocal2 "vault-ops")) "Codex vault-ops must switch to new snapshot"

    $skillsJsonLocal2 = [System.IO.File]::ReadAllText($agySkillsJsonPath) | ConvertFrom-Json
    Assert-True (@($skillsJsonLocal2.entries).Count -eq 2) "skills.json must still have 2 entries after local_skills hash change"
    Assert-True ([string]$skillsJsonLocal2.entries[1].path -ceq ($releaseLocal2.Replace("\", "/"))) "skills.json must replace old <12hex>-<8hex> with new one in-place"

    # KeepReleases=2 should keep releaseLocal1 and releaseLocal2, and prune older plain <12hex> releaseF
    Assert-True (Test-Path -LiteralPath $releaseLocal1 -PathType Container) "previous local_skills release must be kept within KeepReleases=2"
    Assert-True (Test-Path -LiteralPath $releaseLocal2 -PathType Container) "active local_skills release must be kept"
    Assert-True (-not (Test-Path -LiteralPath $releaseF)) "older plain <12hex> release F must be pruned by KeepReleases=2"

    # -------------------------------------------------------------------------
    # Case 13: Fail-closed validations for local_skills in deploy_skills.ps1
    # -------------------------------------------------------------------------
    $badConfigsDir = Join-Path $tempRoot "bad-local-configs"

    # 13a: Collision with public manifest skill
    $badPublicConflict = Join-Path $badConfigsDir "public-conflict.json"
    Write-Utf8 $badPublicConflict (@{
        local_skills = @([ordered]@{ name = "demo-skill"; source = $vaultOpsDir })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badPublicConflict
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills colliding with public manifest skill must fail-closed"

    # 13b: Duplicate name inside local_skills
    $badDupLocal = Join-Path $badConfigsDir "dup-local.json"
    Write-Utf8 $badDupLocal (@{
        local_skills = @(
            [ordered]@{ name = "vault-ops"; source = $vaultOpsDir },
            [ordered]@{ name = "vault-ops"; source = $alphaOpsDir }
        )
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badDupLocal
    )
    Assert-True ($res.ExitCode -ne 0) "duplicate names inside local_skills must fail-closed"

    # 13c: Collision with top-level git archive directory (scripts)
    $badArchiveConflict = Join-Path $badConfigsDir "archive-conflict.json"
    Write-Utf8 $badArchiveConflict (@{
        local_skills = @([ordered]@{ name = "scripts"; source = $vaultOpsDir })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badArchiveConflict
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills colliding with git archive top-level entry must fail-closed"

    # 13d: Missing source directory
    $badMissingDir = Join-Path $badConfigsDir "missing-dir.json"
    Write-Utf8 $badMissingDir (@{
        local_skills = @([ordered]@{ name = "ghost-ops"; source = (Join-Path $localSkillsRoot "does-not-exist") })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badMissingDir
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills with missing source directory must fail-closed"

    # 13e: Existing directory missing SKILL.md
    $noSkillMdDir = Join-Path $localSkillsRoot "no-skill-md"
    Write-Utf8 (Join-Path $noSkillMdDir "README.md") "no skill md here`n"
    $badMissingSkillMd = Join-Path $badConfigsDir "missing-skill-md.json"
    Write-Utf8 $badMissingSkillMd (@{
        local_skills = @([ordered]@{ name = "no-skill-md"; source = $noSkillMdDir })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badMissingSkillMd
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills missing SKILL.md must fail-closed"

    # 13f: Undeclared target client
    $badTarget = Join-Path $badConfigsDir "bad-target.json"
    Write-Utf8 $badTarget (@{
        local_skills = @([ordered]@{ name = "vault-ops"; source = $vaultOpsDir; targets = @("cursor", "unknown-client") })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badTarget
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills with undeclared target client must fail-closed"

    # 13g: Unsupported platform
    $badPlatform = Join-Path $badConfigsDir "bad-platform.json"
    Write-Utf8 $badPlatform (@{
        local_skills = @([ordered]@{ name = "vault-ops"; source = $vaultOpsDir; platforms = @("macos") })
    } | ConvertTo-Json -Depth 6)
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath,
        "-LocalConfigPath", $badPlatform
    )
    Assert-True ($res.ExitCode -ne 0) "local_skills with unsupported platform must fail-closed"

    # Board-only handoff. The public commit has only a receipt reference.
    Write-Host "[handoff] checking receipts, drift, client failure, retry and reverse"
    $board = Join-Path $tempRoot "board"
    $artifacts = Join-Path $board "artifacts\claude-skills"
    $patch = Join-Path $artifacts "claudeskills_1\alpha-ops-1.patch"
    $change = "diff --git a/empty.txt b/empty.txt`n--- a/empty.txt`n+++ b/empty.txt`n@@ -0,0 +1 @@`n+verified`n"
    Write-Utf8 $patch $change
    $original = Join-Path $alphaOpsDir "empty.txt"
    $candidateFile = Join-Path $tempRoot "candidate.txt"
    Write-Utf8 $candidateFile "verified`n"
    $bundleFiles[1].Files["empty.txt"] = $candidateFile
    $expectedHash3 = Compute-ExpectedV1Hash $bundleFiles
    $deployArgs = @("-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath)
    function New-TestHandoff($Card, $Before, $After, $Reverse, $TestCount = 0) {
        $receipt = Join-Path $artifacts "claudeskills_$Card\local-skill.json"
        Write-Utf8 $receipt (@{
            name = "alpha-ops"; before = $Before; after = $After; reverse = $Reverse; offlineTests = $TestCount
            patchCard = 1; patchHash = (Get-FileHash -LiteralPath $patch).Hash.ToLowerInvariant()
        } | ConvertTo-Json)
        $digest = (Get-FileHash -LiteralPath $receipt).Hash.ToLowerInvariant()
        Write-Utf8 (Join-Path $tempRepo "demo-skill\SKILL.md") "public revision $Card`n"
        Invoke-Git $tempRepo @("commit", "-am", "change $Card", "-m", "Local-Skill-Handoff: $Card $digest") | Out-Null
        return @{ CODEX_TASKBOARD_DEPLOY_TARGET_HEAD = (Invoke-Git $tempRepo @("rev-parse", "HEAD")); CODEX_TASKBOARD_DATA_DIR = $board }
    }
    $envG = New-TestHandoff 2 $expectedHash2 $expectedHash3 $false
    # The final head need not itself carry the trailer.
    Write-Utf8 (Join-Path $tempRepo "demo-skill\SKILL.md") "other public change`n"
    Invoke-Git $tempRepo @("commit", "-am", "next change") | Out-Null
    $envG.CODEX_TASKBOARD_DEPLOY_TARGET_HEAD = Invoke-Git $tempRepo @("rev-parse", "HEAD")
    $res = Invoke-Script $tempDeployScript ($deployArgs + "-DryRun") $envG
    Assert-True ($res.ExitCode -eq 0 -and $res.Output.Contains($expectedHash3)) "preview verified bundle: $($res.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $releaseLocal2) "preview must keep previous entry"
    $receiptG = Join-Path $artifacts "claudeskills_2\local-skill.json"
    $pinned = [IO.File]::ReadAllText($receiptG)
    Write-Utf8 $receiptG ($pinned + " ")
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -ne 0 -and $res.Output.Contains("receipt digest mismatch")) "receipt must be pinned"
    Write-Utf8 $receiptG $pinned
    Write-Utf8 $patch "changed"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -ne 0 -and $res.Output.Contains("patch digest mismatch")) "changed patch must stop: $($res.Output)"
    Write-Utf8 $patch $change
    Write-Utf8 $original "newer"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -ne 0 -and [IO.File]::ReadAllText($original) -ceq "newer") "must preserve newer edits"
    Write-Utf8 $original ""
    $cleanJson = [IO.File]::ReadAllText($agySkillsJsonPath)
    Write-Utf8 $agySkillsJsonPath "{invalid"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -ne 0 -and $res.Output.Contains("CONFLICT")) "client conflict must stop: $($res.Output)"
    Assert-True ((Test-SamePath (Get-LinkTarget $linkPath) $releaseLocal2) -and [IO.File]::ReadAllText($original) -ceq "") "previous source and entry must survive failure"
    Write-Utf8 $agySkillsJsonPath $cleanJson
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -eq 0 -and $res.Output.Contains("clients verified")) "handoff should succeed: $($res.Output)"
    $published = Get-LinkTarget $linkPath
    Assert-True ($published.EndsWith($expectedHash3.Substring(0,8)) -and [IO.File]::ReadAllText($original) -ceq "verified`n") "source and entry must both switch"
    Assert-True ([IO.File]::ReadAllText((Join-Path $codexSkillsDir "alpha-ops\empty.txt")) -ceq "verified`n") "client must see verified bytes"
    Assert-True ([IO.File]::ReadAllText((Join-Path $vaultOpsDir "scripts\vault_ops.py")) -ceq "print('vault v2')`n") "other local edits must survive"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -eq 0 -and (Test-SamePath (Get-LinkTarget $linkPath) $published)) "repeat must not reapply"
    # Simulate a power loss between moving the old source aside and placing the new source.
    $saved = @(Get-ChildItem -LiteralPath $runtimeRoot -Directory -Filter ".previous-alpha-ops-*")
    Assert-True ($saved.Count -eq 1) "retry must not create extra backups"
    [IO.Directory]::Move($alphaOpsDir, (Join-Path $tempRoot "simulated-next"))
    [IO.Directory]::Move($saved[0].FullName, (Join-Path $runtimeRoot ".pending-alpha-ops-$($envG.CODEX_TASKBOARD_DEPLOY_TARGET_HEAD)"))
    $res = Invoke-Script $tempDeployScript ($deployArgs + "-DryRun") $envG
    Assert-True ($res.ExitCode -eq 0 -and -not [IO.Directory]::Exists($alphaOpsDir)) "recovery preview must not move files"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -eq 0 -and [IO.File]::ReadAllText($original) -ceq "verified`n") "interrupted replacement must recover: $($res.Output)"
    Write-Utf8 $original "later edit"
    $res = Invoke-Script $tempDeployScript $deployArgs $envG
    Assert-True ($res.ExitCode -ne 0 -and [IO.File]::ReadAllText($original) -ceq "later edit") "retry must not overwrite post-deploy changes"
    Write-Utf8 $original "verified`n"
    $envH = New-TestHandoff 3 $expectedHash3 $expectedHash2 $true
    $res = Invoke-Script $tempDeployScript $deployArgs $envH
    Assert-True ($res.ExitCode -eq 0 -and [IO.File]::ReadAllText($original) -ceq "") "verified reverse handoff: $($res.Output)"
    Assert-True ((Get-LinkTarget $linkPath).EndsWith($expectedHash2.Substring(0,8))) "reverse must restore bundle"
    $beforeFailure = Get-LinkTarget $linkPath
    $badSuite = New-TestHandoff 4 $expectedHash2 $expectedHash3 $false 1
    $res = Invoke-Script $tempDeployScript $deployArgs $badSuite
    Assert-True ($res.ExitCode -ne 0 -and $res.Output.Contains("failed offline regression")) "missing offline suite must stop: $($res.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget $linkPath) $beforeFailure) "failed verification must restore previous snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $codexSkillsDir "alpha-ops")) (Join-Path $beforeFailure "alpha-ops")) "failed verification must restore clients"
    Assert-True ([IO.File]::ReadAllText($original) -ceq "") "failed verification must preserve source"

    # 13h: Corrupted .deploy-meta.json localSkillsHash mismatch must fail-closed on reuse
    $metaLocal2Path = Join-Path $releaseLocal2 ".deploy-meta.json"
    $metaLocal2Attr = [System.IO.File]::GetAttributes($metaLocal2Path)
    [System.IO.File]::SetAttributes($metaLocal2Path, ($metaLocal2Attr -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
    $corruptMeta = [System.IO.File]::ReadAllText($metaLocal2Path) | ConvertFrom-Json
    $corruptMeta.localSkillsHash = "0000000000000000000000000000000000000000000000000000000000000000"
    Write-Utf8 $metaLocal2Path (($corruptMeta | ConvertTo-Json -Depth 5) + "`n")
    $res = Invoke-Script -ScriptPath $tempDeployScript -Arguments @(
        "-TargetHead", $shaF, "-RuntimeRoot", $runtimeRoot, "-LinkPath", $linkPath
    )
    Assert-True ($res.ExitCode -ne 0) "existing release directory with mismatched localSkillsHash in .deploy-meta.json must fail-closed"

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
