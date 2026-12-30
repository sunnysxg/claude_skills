[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$syncScript = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "sync_skills.ps1"))
$tempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$tempRoot = Join-Path $tempBase ("claude-skills-sync-rules-" + [System.Guid]::NewGuid().ToString("N"))
$utf8 = New-Object System.Text.UTF8Encoding($false)
$testCount = 0
$psExe = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh" } else { "powershell" }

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

function Remove-TreeSafe {
    param([Parameter(Mandatory)][string]$RootDir)

    if (-not (Test-Path -LiteralPath $RootDir)) {
        return
    }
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
    Remove-Item -LiteralPath $RootDir -Recurse -Force -ErrorAction SilentlyContinue
}

function Write-Utf8 {
    param(
        [Parameter(Mandatory)][string]$PathValue,
        [AllowEmptyString()][string]$Content
    )

    $parent = Split-Path -Parent $PathValue
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($PathValue, $Content, $script:utf8)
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

function Invoke-SyncRules {
    param(
        [ValidateSet("Sync", "Doctor")][string]$Command,
        [ValidateSet("All", "Skills", "Rules")][string]$Scope = "Rules",
        [string]$Client,
        [switch]$DryRun,
        [switch]$RepairLinks,
        [string]$ScriptPathOverride,
        [string]$ManifestPathOverride,
        [string]$LocalConfigPathOverride,
        [switch]$OmitLocalConfigPath
    )

    $effectiveScript = if ($ScriptPathOverride) { $ScriptPathOverride } else { $syncScript }
    $arguments = @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", $effectiveScript,
        "-Command", $Command,
        "-Scope", $Scope
    )
    if ($ManifestPathOverride) {
        $arguments += @("-ManifestPath", $ManifestPathOverride)
    } elseif (-not $ScriptPathOverride) {
        $arguments += @("-ManifestPath", $manifestPath)
    }
    if (-not $OmitLocalConfigPath) {
        $effectiveLocal = if ($LocalConfigPathOverride) { $LocalConfigPathOverride } else { $localConfigPath }
        $arguments += @("-LocalConfigPath", $effectiveLocal)
    }
    if ($Client) { $arguments += @("-Client", $Client) }
    if ($DryRun) {
        $arguments += "-DryRun"
    }
    if ($RepairLinks) {
        $arguments += "-RepairLinks"
    }
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $output = & $script:psExe @arguments 2>&1 | Out-String
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $previousErrorAction
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output = $output
    }
}

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null
    $sourceRoot = Join-Path $tempRoot "source"
    $ethosPath = Join-Path $sourceRoot "global\ETHOS.md"
    $cursorPath = Join-Path $tempRoot "cursor\rules\claude-skills-ethos.mdc"
    $legacyCursorPath = Join-Path $tempRoot "cursor\rules\claude-skills-common.mdc"
    $codexPath = Join-Path $tempRoot "codex\AGENTS.md"
    $agyRulesDir = Join-Path $tempRoot "antigravity\config\rules"
    $agyShard1Path = Join-Path $agyRulesDir "claude-skills-ethos-01.md"
    $agyShard2Path = Join-Path $agyRulesDir "claude-skills-ethos-02.md"
    $agyShard3Path = Join-Path $agyRulesDir "claude-skills-ethos-03.md"
    $legacyAgyAgentsPath = Join-Path $tempRoot "antigravity\AGENTS.md"
    $agySkillsJsonPath = Join-Path $tempRoot "antigravity\config\skills.json"
    $manifestPath = Join-Path $tempRoot "manifest.json"
    $localConfigPath = Join-Path $tempRoot "local.json"

    $cjkRule = "- " + [char]0x89C4 + [char]0x5219 + [char]0x4E00
    $newCjkRule = "- " + [char]0x65B0 + [char]0x89C4 + [char]0x5219
    Write-Utf8 $ethosPath "# Ethos`n`n$cjkRule`n- Rule two`n"
    Write-Utf8 (Join-Path $sourceRoot "demo-skill\SKILL.md") "---`nname: demo-skill`ndescription: demo`n---`nbody`n"
    $manifest = [ordered]@{
        version = 1
        supported_platforms = @("windows", "linux")
        source_root = $sourceRoot
        native_clients = [ordered]@{}
        clients = [ordered]@{
            cursor = [ordered]@{
                root = (Join-Path $tempRoot "cursor\skills")
                enabled_by_default = $true
                windows_link_type = "junction"
                unix_link_type = "symlink"
            }
            codex = [ordered]@{
                root = (Join-Path $tempRoot "codex\skills")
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
                name = "global-ethos"
                legacy_names = @("global-common")
                source = "global/ETHOS.md"
                platforms = @("windows", "linux")
                targets = @(
                    [ordered]@{
                        client = "cursor"
                        path = $cursorPath
                        legacy_paths = @($legacyCursorPath)
                        mode = "cursor_mdc"
                    },
                    [ordered]@{
                        client = "codex"
                        path = $codexPath
                        mode = "managed_block"
                        legacy_exact_content = "@skills/global/AGENTS.md"
                    },
                    [ordered]@{
                        client = "antigravity"
                        path = $agyRulesDir
                        file_prefix = "claude-skills-ethos"
                        max_shard_bytes = 260
                        legacy_block_paths = @($legacyAgyAgentsPath)
                        mode = "antigravity_rules_dir"
                    }
                )
            }
        )
        skills = @(
            [ordered]@{
                name = "demo-skill"
                source = "demo-skill"
                platforms = @("windows", "linux")
                targets = @("antigravity")
            }
        )
        aliases = @()
    }
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 10)
    Write-Utf8 $localConfigPath (@{
        machine_id = "test-host"
        clients = @{
            cursor = @{ enabled = $true }
            codex = @{ enabled = $true }
            antigravity = @{ enabled = $true }
        }
        skills = @{}
    } | ConvertTo-Json -Depth 6)

    $result = Invoke-SyncRules -Command Sync -DryRun
    Assert-True ($result.ExitCode -eq 0) "dry-run should succeed: $($result.Output)"
    Assert-True (-not (Test-Path -LiteralPath $cursorPath)) "dry-run must not create Cursor rule"
    Assert-True (-not (Test-Path -LiteralPath $codexPath)) "dry-run must not create Codex rule"
    Assert-True (-not (Test-Path -LiteralPath $agyShard1Path)) "dry-run must not create Antigravity rule shard"

    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor should fail while rule targets are missing"

    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "initial Sync should create all rule targets: $($result.Output)"
    $cursorContent = [System.IO.File]::ReadAllText($cursorPath)
    $codexContent = [System.IO.File]::ReadAllText($codexPath)
    $agyRuleContent = [System.IO.File]::ReadAllText($agyShard1Path)
    Assert-True ($cursorContent.StartsWith("---`n")) "Cursor rule must start with MDC frontmatter"
    Assert-True ($cursorContent.Contains("description: Global rules generated from claude_skills/global/ETHOS.md")) "Cursor rule frontmatter must reference global/ETHOS.md"
    Assert-True ($cursorContent.Contains("alwaysApply: true")) "Cursor rule must always apply"
    Assert-True ($cursorContent.Contains("<!-- BEGIN claude_skills:global-ethos -->")) "Cursor rule must contain managed markers"
    Assert-True ($codexContent.Contains($cjkRule)) "Codex block must contain ETHOS body"
    Assert-True ($agyRuleContent.StartsWith("---`ntrigger: always_on`n")) "Antigravity rule shard must start with always_on frontmatter"
    Assert-True ($agyRuleContent.Contains("description: `"Global rules generated from claude_skills/global/ETHOS.md (part 1/1)`"")) "Antigravity rule shard frontmatter must record source and part 1/1"
    Assert-True ($agyRuleContent.Contains($cjkRule)) "Antigravity modular rule shard must contain ETHOS body"

    $cursorHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $cursorPath).Hash
    $codexHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $agyHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $agyShard1Path).Hash
    $cursorTime = (Get-Item -LiteralPath $cursorPath).LastWriteTimeUtc
    $codexTime = (Get-Item -LiteralPath $codexPath).LastWriteTimeUtc
    $agyTime = (Get-Item -LiteralPath $agyShard1Path).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "second Sync should succeed"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $cursorPath).Hash -eq $cursorHash) "second Sync must not change Cursor content"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $codexHash) "second Sync must not change Codex content"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agyShard1Path).Hash -eq $agyHash) "second Sync must not change Antigravity shard content"
    Assert-True ((Get-Item -LiteralPath $cursorPath).LastWriteTimeUtc -eq $cursorTime) "second Sync must not rewrite Cursor file"
    Assert-True ((Get-Item -LiteralPath $codexPath).LastWriteTimeUtc -eq $codexTime) "second Sync must not rewrite Codex file"
    Assert-True ((Get-Item -LiteralPath $agyShard1Path).LastWriteTimeUtc -eq $agyTime) "second Sync must not rewrite Antigravity shard file"

    $begin = "<!-- BEGIN claude_skills:global-ethos -->"
    $end = "<!-- END claude_skills:global-ethos -->"
    $blockStart = $codexContent.IndexOf($begin, [System.StringComparison]::Ordinal)
    $blockEnd = $codexContent.IndexOf($end, [System.StringComparison]::Ordinal) + $end.Length
    $block = $codexContent.Substring($blockStart, $blockEnd - $blockStart)
    $prefix = "local prefix with trailing spaces  `r`n`r`n"
    $suffix = "`r`n`r`nlocal suffix with trailing spaces  "
    Write-Utf8 $codexPath ($prefix + $block.Replace("`n", "`r`n") + $suffix)
    Write-Utf8 $agyShard1Path "---`ntrigger: always_on`n---`n$begin`nstale shard body`n$end`n"
    Write-Utf8 $ethosPath "# Ethos v2`n`n$newCjkRule`n"

    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor should detect stale generated rules"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync should update stale generated rules: $($result.Output)"
    $updatedCodex = [System.IO.File]::ReadAllText($codexPath)
    $updatedAgy = [System.IO.File]::ReadAllText($agyShard1Path)
    Assert-True ($updatedCodex.StartsWith($prefix)) "Codex prefix outside managed block must be preserved"
    Assert-True ($updatedCodex.EndsWith($suffix)) "Codex suffix outside managed block must be preserved"
    Assert-True ($updatedCodex.Contains($newCjkRule)) "Codex managed body must update from ETHOS"
    Assert-True ($updatedAgy.Contains("trigger: always_on")) "Antigravity shard must retain always_on frontmatter"
    Assert-True ($updatedAgy.Contains($newCjkRule)) "Antigravity shard must update from ETHOS"

    # -------------------------------------------------------------------------
    # Legacy upgrade & decoupling:
    # - Codex: global-common -> global-ethos in-place replacement
    # - Cursor: safe cleanup of legacy managed claude-skills-common.mdc
    # - Antigravity: migrate legacy global-common / global-ethos block OUT of
    #   ~/.gemini/AGENTS.md into ~/.gemini/config/rules/claude-skills-ethos-*.md,
    #   preserving machine-private content (e.g. wuying cpu005) or removing
    #   managed-only ~/.gemini/AGENTS.md (e.g. SeraCC).
    # -------------------------------------------------------------------------
    $legacyBegin = "<!-- BEGIN claude_skills:global-common -->"
    $legacyEnd = "<!-- END claude_skills:global-common -->"
    if (Test-Path -LiteralPath $cursorPath) { Remove-Item -LiteralPath $cursorPath -Force }
    if (Test-Path -LiteralPath $agyShard1Path) { Remove-Item -LiteralPath $agyShard1Path -Force }
    Write-Utf8 $legacyCursorPath "---`ndescription: Global rules generated from claude_skills/global/COMMON.md`nalwaysApply: true`n---`n$legacyBegin`n# Old Common`n$legacyEnd`n"
    Write-Utf8 $codexPath ($prefix + "$legacyBegin`r`n# Old Common`r`n$legacyEnd" + $suffix)
    Write-Utf8 $legacyAgyAgentsPath ($prefix + "$legacyBegin`r`n@[Global Common Rules](~/.claude/skills/global/COMMON.md)`r`n$legacyEnd" + $suffix)

    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor should fail while legacy blocks and legacy Cursor file remain"

    $legacyCodexHashBeforeDry = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $legacyAgyHashBeforeDry = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyAgyAgentsPath).Hash
    $result = Invoke-SyncRules -Command Sync -DryRun
    Assert-True ($result.ExitCode -eq 0) "DryRun legacy upgrade should succeed: $($result.Output)"
    Assert-True (Test-Path -LiteralPath $legacyCursorPath -PathType Leaf) "DryRun must not remove legacy managed Cursor rule"
    Assert-True (-not (Test-Path -LiteralPath $cursorPath)) "DryRun must not create new Cursor rule"
    Assert-True (-not (Test-Path -LiteralPath $agyShard1Path)) "DryRun must not create new Antigravity rule shard"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $legacyCodexHashBeforeDry) "DryRun must not modify Codex legacy block"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $legacyAgyAgentsPath).Hash -eq $legacyAgyHashBeforeDry) "DryRun must not modify Antigravity legacy AGENTS.md"

    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync should smoothly upgrade global-common -> global-ethos and decouple Antigravity AGENTS.md: $($result.Output)"
    Assert-True (Test-Path -LiteralPath $cursorPath -PathType Leaf) "new claude-skills-ethos.mdc must be created"
    Assert-True (-not (Test-Path -LiteralPath $legacyCursorPath)) "legacy managed claude-skills-common.mdc must be removed"
    Assert-True (Test-Path -LiteralPath $agyShard1Path -PathType Leaf) "new Antigravity claude-skills-ethos-01.md must be created"
    $upgradedCodex = [System.IO.File]::ReadAllText($codexPath)
    $strippedAgyAgents = [System.IO.File]::ReadAllText($legacyAgyAgentsPath)
    Assert-True ($upgradedCodex.StartsWith($prefix) -and $upgradedCodex.EndsWith($suffix)) "legacy Codex upgrade must preserve local prefix and suffix"
    Assert-True ($upgradedCodex.Contains($begin) -and $upgradedCodex.Contains($end) -and $upgradedCodex.Contains($newCjkRule)) "legacy Codex upgrade must contain single global-ethos block with new body"
    Assert-True (-not $upgradedCodex.Contains($legacyBegin) -and -not $upgradedCodex.Contains($legacyEnd)) "legacy Codex upgrade must not leave global-common markers behind"
    Assert-True ($strippedAgyAgents -ceq ("local prefix with trailing spaces  `r`n`r`nlocal suffix with trailing spaces  ")) "Antigravity legacy AGENTS.md strip must preserve exact local prefix/suffix including trailing spaces"
    Assert-True (-not $strippedAgyAgents.Contains("claude_skills:")) "Antigravity legacy AGENTS.md must have zero managed markers left"

    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 0) "Doctor must pass after decoupling Antigravity AGENTS.md: $($result.Output)"

    # Wuying cpu005 scenario: local header + trailing global-ethos managed_include block -> strip block, keep cpu005 intact & untouched on re-Sync
    $wuyingCpu005Local = "# Local Facts`n`n## cpu005`n`n- SSH target: xgsun@10.101.1.5`n- Proxy: 127.0.0.1:7897`n"
    Write-Utf8 $legacyAgyAgentsPath ($wuyingCpu005Local + "`n$begin`n@[Global Ethos](~/.claude/skills/global/ETHOS.md)`n$end`n")
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor must flag lingering global-ethos block inside ~/.gemini/AGENTS.md"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync must strip global-ethos block from ~/.gemini/AGENTS.md preserving cpu005: $($result.Output)"
    Assert-True (([System.IO.File]::ReadAllText($legacyAgyAgentsPath)) -ceq $wuyingCpu005Local) "cpu005 local facts in ~/.gemini/AGENTS.md must remain byte-for-byte intact"
    $wuyingAgyMtime = (Get-Item -LiteralPath $legacyAgyAgentsPath).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "subsequent Sync with pure machine-private ~/.gemini/AGENTS.md must succeed"
    Assert-True ((Get-Item -LiteralPath $legacyAgyAgentsPath).LastWriteTimeUtc -eq $wuyingAgyMtime) "pure machine-private ~/.gemini/AGENTS.md must never be rewritten on subsequent Sync"
    Assert-True (-not $result.Output.Contains("SKIP:")) "pure machine-private ~/.gemini/AGENTS.md must not emit noisy SKIP warnings"

    # SeraCC scenario: managed-only ~/.gemini/AGENTS.md (no local content outside block) -> removed cleanly
    Write-Utf8 $legacyAgyAgentsPath "$begin`r`n@[Global Ethos](~/.claude/skills/global/ETHOS.md)`r`n$end`r`n"
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor must flag managed-only legacy ~/.gemini/AGENTS.md"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync must delete managed-only legacy ~/.gemini/AGENTS.md: $($result.Output)"
    Assert-True (-not (Test-Path -LiteralPath $legacyAgyAgentsPath)) "managed-only legacy ~/.gemini/AGENTS.md must be deleted so no empty rule file remains"

    # Malformed markers in ~/.gemini/AGENTS.md must fail-closed with CONFLICT and zero partial writes
    Write-Utf8 $legacyAgyAgentsPath ($wuyingCpu005Local + "`n$begin`nmissing end marker`n")
    $malformedAgyAgentsHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyAgyAgentsPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "malformed markers in legacy ~/.gemini/AGENTS.md must fail-closed"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $legacyAgyAgentsPath).Hash -eq $malformedAgyAgentsHash) "malformed legacy ~/.gemini/AGENTS.md must never be modified or deleted"
    Remove-Item -LiteralPath $legacyAgyAgentsPath -Force

    # -------------------------------------------------------------------------
    # Multi-shard Antigravity splitting (max_shard_bytes = 260), fenced code
    # block `## ` preservation, stale shard cleanup, and unmanaged file safety
    # -------------------------------------------------------------------------
    $multiSectionEthos = (
        "# Ethos Title`n`nIntro line.`n`n" +
        "## Section One`n`n``````markdown`n## Not A Split Heading Inside Fence`n```````nBody one padding text.`n`n" +
        "## Section Two`n`nBody two with enough padding text so Section Two plus Section Three exceeds the 260-byte shard packing threshold.`n`n" +
        "## Section Three`n`nBody three with enough padding text so Section Two plus Section Three exceeds the 260-byte shard packing threshold.`n"
    )
    Write-Utf8 $ethosPath $multiSectionEthos
    $userCustomAgyRule = Join-Path $agyRulesDir "my-personal-rule.md"
    $unmanagedNumberedAgyRule = Join-Path $agyRulesDir "claude-skills-ethos-99.md"
    Write-Utf8 $userCustomAgyRule "---`ntrigger: always_on`n---`nMy personal rule`n"
    Write-Utf8 $unmanagedNumberedAgyRule "---`ntrigger: always_on`n---`nUnmanaged numbered file without markers`n"

    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "multi-shard Sync should create 3 Antigravity rule shards: $($result.Output)"
    Assert-True ((Test-Path -LiteralPath $agyShard1Path -PathType Leaf) -and
        (Test-Path -LiteralPath $agyShard2Path -PathType Leaf) -and
        (Test-Path -LiteralPath $agyShard3Path -PathType Leaf)) "all 3 Antigravity shards (-01, -02, -03) must exist"
    $s1Text = [System.IO.File]::ReadAllText($agyShard1Path)
    $s2Text = [System.IO.File]::ReadAllText($agyShard2Path)
    $s3Text = [System.IO.File]::ReadAllText($agyShard3Path)
    Assert-True ($s1Text.Contains("(part 1/3)") -and $s1Text.Contains("## Section One") -and $s1Text.Contains("## Not A Split Heading Inside Fence")) "shard 01 must keep fenced ## together with Section One"
    Assert-True ($s2Text.Contains("(part 2/3)") -and $s2Text.Contains("## Section Two")) "shard 02 must contain Section Two"
    Assert-True ($s3Text.Contains("(part 3/3)") -and $s3Text.Contains("## Section Three")) "shard 03 must contain Section Three"
    Assert-True ((Test-Path -LiteralPath $userCustomAgyRule -PathType Leaf) -and (Test-Path -LiteralPath $unmanagedNumberedAgyRule -PathType Leaf)) "unrelated and unmanaged rule files in ~/.gemini/config/rules must remain untouched"

    # Shrink ETHOS back to 1 shard -> managed -02 and -03 must be flagged by Doctor and removed by Sync, while unmanaged -99 stays
    Write-Utf8 $ethosPath "# Ethos v2`n`n$newCjkRule`n"
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor must flag stale extra Antigravity shards (-02, -03) after ETHOS shrinks"
    $result = Invoke-SyncRules -Command Sync -DryRun
    Assert-True ($result.ExitCode -eq 0) "DryRun shard shrink should succeed"
    Assert-True ((Test-Path -LiteralPath $agyShard2Path -PathType Leaf) -and (Test-Path -LiteralPath $agyShard3Path -PathType Leaf)) "DryRun must not delete stale Antigravity shards"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync must clean up stale managed Antigravity shards (-02, -03): $($result.Output)"
    Assert-True ((Test-Path -LiteralPath $agyShard1Path -PathType Leaf) -and
        (-not (Test-Path -LiteralPath $agyShard2Path)) -and
        (-not (Test-Path -LiteralPath $agyShard3Path))) "managed stale shards -02 and -03 must be deleted while -01 updates to (part 1/1)"
    Assert-True ((Test-Path -LiteralPath $userCustomAgyRule -PathType Leaf) -and (Test-Path -LiteralPath $unmanagedNumberedAgyRule -PathType Leaf)) "unmanaged files in ~/.gemini/config/rules must never be deleted during shard cleanup"
    Remove-Item -LiteralPath $unmanagedNumberedAgyRule -Force
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 0) "Doctor must pass after stale shard cleanup: $($result.Output)"

    # Lingering legacy managed Cursor file even when new file is current -> Doctor flags, Sync removes
    Write-Utf8 $legacyCursorPath "---`nalwaysApply: true`n---`n$legacyBegin`nold`n$legacyEnd`n"
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 1) "Doctor must flag lingering legacy managed Cursor rule"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync must clean lingering legacy managed Cursor rule: $($result.Output)"
    Assert-True (-not (Test-Path -LiteralPath $legacyCursorPath)) "lingering legacy managed Cursor rule must be deleted by Sync"

    # Unmanaged file at legacy Cursor path must NEVER be deleted
    Write-Utf8 $legacyCursorPath "unmanaged user cursor rule without markers`n"
    $unmanagedLegacyHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyCursorPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "Sync must succeed while leaving unmanaged file at legacy Cursor path untouched: $($result.Output)"
    Assert-True ((Test-Path -LiteralPath $legacyCursorPath -PathType Leaf) -and
        ((Get-FileHash -Algorithm SHA256 -LiteralPath $legacyCursorPath).Hash -eq $unmanagedLegacyHash)) "unmanaged file at legacy Cursor path must NEVER be deleted"
    $result = Invoke-SyncRules -Command Doctor
    Assert-True ($result.ExitCode -eq 0) "Doctor must not treat unmanaged file at legacy Cursor path as a managed residue: $($result.Output)"

    # Malformed legacy Cursor file must report CONFLICT and never be deleted
    Write-Utf8 $legacyCursorPath "$legacyBegin`nmissing end marker`n"
    $malformedLegacyCursorHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyCursorPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "malformed legacy Cursor file must fail-closed with CONFLICT"
    Assert-True ((Test-Path -LiteralPath $legacyCursorPath -PathType Leaf) -and
        ((Get-FileHash -Algorithm SHA256 -LiteralPath $legacyCursorPath).Hash -eq $malformedLegacyCursorHash)) "malformed legacy Cursor file must not be deleted"
    Remove-Item -LiteralPath $legacyCursorPath -Force

    # Malformed legacy markers in Codex must fail-closed without overwriting
    Write-Utf8 $codexPath "$legacyBegin`nmissing end`n"
    $malformedLegacyCodexHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "malformed legacy markers in Codex must fail-closed"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $malformedLegacyCodexHash) "malformed legacy Codex file must not be overwritten"

    # Dual current + legacy markers in Codex must fail-closed without overwriting
    Write-Utf8 $codexPath "$legacyBegin`nold`n$legacyEnd`n`n$begin`nnew`n$end`n"
    $dualCodexHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "dual current + legacy markers in Codex must fail-closed"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $dualCodexHash) "dual-marker Codex file must not be overwritten"
    # Restore clean Codex file for subsequent tests
    Write-Utf8 $codexPath ($upgradedCodex)

    # Antigravity skills.json manifest tests (isolated Scope=Skills)
    $result = Invoke-SyncRules -Command Sync -Scope Skills -DryRun
    Assert-True ($result.ExitCode -eq 0) "skills.json dry-run should succeed: $($result.Output)"
    Assert-True (-not (Test-Path -LiteralPath $agySkillsJsonPath)) "skills.json dry-run must not create file"

    $result = Invoke-SyncRules -Command Doctor -Scope Skills
    Assert-True ($result.ExitCode -eq 1) "Doctor should fail while skills.json is missing"

    $result = Invoke-SyncRules -Command Sync -Scope Skills
    Assert-True ($result.ExitCode -eq 0) "initial skills.json Sync should succeed: $($result.Output)"
    $agySkillsObj = Get-Content -LiteralPath $agySkillsJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($agySkillsObj.entries).Count -eq 1) "skills.json should contain 1 entry"
    Assert-True ((@($agySkillsObj.entries[0].include_only) -join ",") -eq "demo-skill") "skills.json include_only should list demo-skill"

    $skillsJsonTime = (Get-Item -LiteralPath $agySkillsJsonPath).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $result = Invoke-SyncRules -Command Sync -Scope Skills
    Assert-True ($result.ExitCode -eq 0) "second skills.json Sync should succeed"
    Assert-True ((Get-Item -LiteralPath $agySkillsJsonPath).LastWriteTimeUtc -eq $skillsJsonTime) "second skills.json Sync must not rewrite file"

    # Preserve existing user entries and top-level keys in skills.json
    $customSkillsJson = @{
        inherits = @(@{ path = "/other/skills.json" })
        entries = @(@{ path = "/other/team-skills" })
    } | ConvertTo-Json -Depth 6
    Write-Utf8 $agySkillsJsonPath $customSkillsJson
    $result = Invoke-SyncRules -Command Sync -Scope Skills
    Assert-True ($result.ExitCode -eq 0) "skills.json Sync should append repo entry while preserving user entries: $($result.Output)"
    $mergedObj = Get-Content -LiteralPath $agySkillsJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($mergedObj.inherits).Count -eq 1) "skills.json must preserve existing inherits"
    Assert-True (@($mergedObj.entries).Count -eq 2) "skills.json must preserve existing user entries"

    # Malformed skills.json must report conflict and not overwrite
    Write-Utf8 $agySkillsJsonPath "{ broken json"
    $brokenHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash
    $result = Invoke-SyncRules -Command Sync -Scope Skills
    Assert-True ($result.ExitCode -eq 1) "malformed skills.json must fail Sync"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $agySkillsJsonPath).Hash -eq $brokenHash) "malformed skills.json must not be overwritten"

    Write-Utf8 $codexPath "@skills/global/AGENTS.md`r`n"
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 0) "exact legacy Codex bootstrap should migrate"
    $migratedCodex = [System.IO.File]::ReadAllText($codexPath)
    Assert-True (-not $migratedCodex.Contains("@skills/global/AGENTS.md")) "legacy bootstrap must be removed"
    Assert-True ($migratedCodex.Contains($newCjkRule)) "migrated Codex file must contain COMMON"

    Write-Utf8 $codexPath "$begin`nmissing end marker`n"
    $malformedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "malformed markers must block Sync"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $malformedHash) "malformed target must not be overwritten"

    Write-Utf8 $codexPath "@skills/global/AGENTS.md`n"
    Write-Utf8 $cursorPath "unmanaged user file`n"
    $unmanagedCursorHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $cursorPath).Hash
    $blockedCodexHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
    $result = Invoke-SyncRules -Command Sync
    Assert-True ($result.ExitCode -eq 1) "unmanaged dedicated Cursor file must be treated as a conflict"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $cursorPath).Hash -eq $unmanagedCursorHash) "unmanaged Cursor file must not be overwritten"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash -eq $blockedCodexHash) "a rule conflict must prevent partial writes to other targets"

    # -------------------------------------------------------------------------
    # Local skills standalone non-snapshot mode: Cursor/Codex link to external source,
    # Antigravity skips external local_skill cleanly without injecting invalid rel path.
    # -------------------------------------------------------------------------
    $externalLocalSkillDir = Join-Path $tempRoot "external-local-skills\local-one"
    Write-Utf8 (Join-Path $externalLocalSkillDir "SKILL.md") "---`nname: local-one`ndescription: local`n---`nbody`n"

    $standaloneLocalConfig = Join-Path $tempRoot "standalone-local.json"
    Write-Utf8 $standaloneLocalConfig (@{
        machine_id = "test-host"
        clients = @{
            cursor = @{ enabled = $true }
            codex = @{ enabled = $true }
            antigravity = @{ enabled = $true }
        }
        skills = @{}
        local_skills = @(
            [ordered]@{
                name = "local-one"
                source = "external-local-skills/local-one"
                platforms = @("windows", "linux")
                targets = @("cursor", "codex", "antigravity")
                enabled = $true
            }
        )
    } | ConvertTo-Json -Depth 8)

    # Reset valid skills.json before standalone test
    if (Test-Path -LiteralPath $agySkillsJsonPath) {
        Remove-Item -LiteralPath $agySkillsJsonPath -Force
    }
    $result = Invoke-SyncRules -Command Sync -Scope Skills -LocalConfigPathOverride $standaloneLocalConfig
    Assert-True ($result.ExitCode -eq 0) "standalone Sync with external local_skills should succeed: $($result.Output)"
    Assert-True ($result.Output.Contains("skipped external local_skill 'local-one'")) "standalone Antigravity sync should clearly report skipping external local_skill"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $tempRoot "cursor\skills\local-one")) $externalLocalSkillDir) "Cursor standalone junction should point to external local_skill"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $tempRoot "codex\skills\local-one")) $externalLocalSkillDir) "Codex standalone junction should point to external local_skill"
    $standaloneAgyObj = Get-Content -LiteralPath $agySkillsJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ((@($standaloneAgyObj.entries[0].include_only) -join ",") -ceq "demo-skill") "standalone Antigravity include_only must not include non-existent external local_skill rel path"

    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $standaloneLocalConfig
    Assert-True ($result.ExitCode -eq 0) "standalone Doctor with external local_skills should pass: $($result.Output)"

    # -------------------------------------------------------------------------
    # Snapshot mode: auto-discover <RuntimeRoot>/sync.local.json without -LocalConfigPath,
    # overlay local_skills into snapshot source, and replace releases/<12hex> -> <12hex>-<8hex>.
    # -------------------------------------------------------------------------
    $snapRuntimeRoot = Join-Path $tempRoot "snap-runtime"
    $oldPlainRelease = Join-Path $snapRuntimeRoot "releases\111111111111"
    $newHashedRelease = Join-Path $snapRuntimeRoot "releases\111111111111-deadbeef"
    New-Item -ItemType Directory -Path (Join-Path $newHashedRelease "scripts") -Force | Out-Null
    Copy-Item -LiteralPath $syncScript -Destination (Join-Path $newHashedRelease "scripts\sync_skills.ps1")
    Write-Utf8 (Join-Path $newHashedRelease "demo-skill\SKILL.md") "---`nname: demo-skill`ndescription: demo`n---`n"
    Write-Utf8 (Join-Path $newHashedRelease "local-one\SKILL.md") "---`nname: local-one`ndescription: snap local`n---`n"
    Write-Utf8 (Join-Path $newHashedRelease ".deploy-meta.json") (@{
        commit = "1111111111111111111111111111111111111111"
        shortCommit = "111111111111"
        localSkillsHash = "deadbeef00000000000000000000000000000000000000000000000000000000"
        localSkills = @("local-one")
    } | ConvertTo-Json -Depth 5)

    $snapCursorSkills = Join-Path $tempRoot "snap-clients\cursor\skills"
    $snapCodexSkills = Join-Path $tempRoot "snap-clients\codex\skills"
    $snapAgySkillsJson = Join-Path $tempRoot "snap-clients\antigravity\config\skills.json"
    $snapManifest = [ordered]@{
        version = 1
        supported_platforms = @("windows", "linux")
        source_root = "."
        native_clients = [ordered]@{}
        clients = [ordered]@{
            cursor = [ordered]@{
                root = $snapCursorSkills
                enabled_by_default = $true
                windows_link_type = "junction"
                unix_link_type = "symlink"
            }
            codex = [ordered]@{
                root = $snapCodexSkills
                enabled_by_default = $true
                windows_link_type = "junction"
                unix_link_type = "symlink"
            }
            antigravity = [ordered]@{
                root = $snapAgySkillsJson
                enabled_by_default = $true
                windows_link_type = "antigravity_skills_json"
                unix_link_type = "antigravity_skills_json"
            }
        }
        managed_rules = @()
        skills = @(
            [ordered]@{
                name = "demo-skill"
                source = "demo-skill"
                platforms = @("windows", "linux")
                targets = @("cursor", "codex", "antigravity")
            }
        )
        aliases = @()
    }
    Write-Utf8 (Join-Path $newHashedRelease "skills.manifest.json") (($snapManifest | ConvertTo-Json -Depth 10) + "`n")
    Write-Utf8 (Join-Path $snapRuntimeRoot "sync.local.json") (@{
        machine_id = "snap-host"
        local_skills = @(
            [ordered]@{
                name = "local-one"
                source = $externalLocalSkillDir
            }
        )
    } | ConvertTo-Json -Depth 6)

    # Seed skills.json with old <12hex> release path + third-party entry
    Write-Utf8 $snapAgySkillsJson (@{
        entries = @(
            [ordered]@{ path = "/other/custom-skills" },
            [ordered]@{ path = $oldPlainRelease.Replace("\", "/"); include_only = @("demo-skill") }
        )
    } | ConvertTo-Json -Depth 6)

    $snapSyncScript = Join-Path $newHashedRelease "scripts\sync_skills.ps1"
    $result = Invoke-SyncRules -Command Sync -Scope Skills -RepairLinks -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 0) "snapshot Sync without -LocalConfigPath should auto-discover <RuntimeRoot>/sync.local.json and succeed: $($result.Output)"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $snapCursorSkills "local-one")) (Join-Path $newHashedRelease "local-one")) "snapshot Cursor local-one junction must point inside snapshot"
    Assert-True (Test-SamePath (Get-LinkTarget (Join-Path $snapCodexSkills "local-one")) (Join-Path $newHashedRelease "local-one")) "snapshot Codex local-one junction must point inside snapshot"

    $snapAgyObj = Get-Content -LiteralPath $snapAgySkillsJson -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($snapAgyObj.entries).Count -eq 2) "snapshot skills.json must replace <12hex> with <12hex>-<8hex> in-place"
    Assert-True ([string]$snapAgyObj.entries[1].path -ceq ($newHashedRelease.Replace("\", "/"))) "snapshot skills.json path must update to <12hex>-<8hex>"
    Assert-True ((@($snapAgyObj.entries[1].include_only) -join ",") -ceq "demo-skill,local-one") "snapshot skills.json include_only must contain demo-skill and local-one"

    $result = Invoke-SyncRules -Command Doctor -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 0) "snapshot Doctor without -LocalConfigPath must pass: $($result.Output)"

    # Retiring a skill removes only links to its old managed source.
    $snapManifestPath = Join-Path $newHashedRelease "skills.manifest.json"
    $snapManifest = Get-Content -LiteralPath $snapManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $snapManifest | Add-Member -NotePropertyName retired_skills -NotePropertyValue @("retired-demo", "private-demo")
    Write-Utf8 $snapManifestPath ($snapManifest | ConvertTo-Json -Depth 10)
    $oldSkill = Join-Path $oldPlainRelease "retired-demo"
    Write-Utf8 (Join-Path $oldSkill "SKILL.md") "old skill"
    $managedLink = Join-Path $snapCursorSkills "retired-demo"
    New-Item -ItemType Junction -Path $managedLink -Target $oldSkill | Out-Null
    $privateDirectory = Join-Path $snapCodexSkills "retired-demo"
    Write-Utf8 (Join-Path $privateDirectory "SKILL.md") "private skill"
    $externalSkill = Join-Path $tempRoot "outside\private-demo"
    Write-Utf8 (Join-Path $externalSkill "SKILL.md") "external skill"
    $externalLink = Join-Path $snapCursorSkills "private-demo"
    New-Item -ItemType Junction -Path $externalLink -Target $externalSkill | Out-Null

    $result = Invoke-SyncRules -Command Doctor -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 1 -and $result.Output.Contains("Retired skill link remains")) "Doctor must flag old managed skill links"
    $result = Invoke-SyncRules -Command Sync -DryRun -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 0 -and $result.Output.Contains("Would remove retired skill link") -and (Test-Path -LiteralPath $managedLink)) "DryRun must leave the old managed link intact"
    $result = Invoke-SyncRules -Command Sync -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 0 -and -not (Test-Path -LiteralPath $managedLink)) "Sync must unlink the old managed skill"
    Assert-True ((Test-Path -LiteralPath (Join-Path $oldSkill "SKILL.md")) -and
        (Test-Path -LiteralPath (Join-Path $privateDirectory "SKILL.md")) -and
        (Test-SamePath (Get-LinkTarget $externalLink) $externalSkill)) "Sync must preserve snapshots, private directories and external links"
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 0) "Doctor must pass after retirement"

    # Duplicate <12hex> + <12hex>-<8hex> in skills.json must report DuplicateRepoEntry CONFLICT
    Write-Utf8 $snapAgySkillsJson (@{
        entries = @(
            [ordered]@{ path = $oldPlainRelease.Replace("\", "/"); include_only = @("demo-skill") },
            [ordered]@{ path = $newHashedRelease.Replace("\", "/"); include_only = @("demo-skill", "local-one") }
        )
    } | ConvertTo-Json -Depth 6)
    $dupSnapHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $snapAgySkillsJson).Hash
    $result = Invoke-SyncRules -Command Sync -Scope Skills -ScriptPathOverride $snapSyncScript -OmitLocalConfigPath
    Assert-True ($result.ExitCode -eq 1) "duplicate <12hex> + <12hex>-<8hex> entries in skills.json must fail-closed"
    Assert-True ($result.Output.Contains("CONFLICT")) "duplicate release entries must print CONFLICT"
    Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $snapAgySkillsJson).Hash -eq $dupSnapHash) "duplicate release entries must not overwrite skills.json"

    # -------------------------------------------------------------------------
    # Fail-closed local_skills validation in sync_skills.ps1
    # -------------------------------------------------------------------------
    $badSyncPublicDup = Join-Path $tempRoot "bad-public-dup.json"
    Write-Utf8 $badSyncPublicDup (@{
        local_skills = @([ordered]@{ name = "demo-skill"; source = $externalLocalSkillDir })
    } | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $badSyncPublicDup
    Assert-True ($result.ExitCode -ne 0) "sync_skills must fail-closed when local_skills collides with public manifest skill"

    $badSyncInternalDup = Join-Path $tempRoot "bad-internal-dup.json"
    Write-Utf8 $badSyncInternalDup (@{
        local_skills = @(
            [ordered]@{ name = "local-one"; source = $externalLocalSkillDir },
            [ordered]@{ name = "local-one"; source = $externalLocalSkillDir }
        )
    } | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $badSyncInternalDup
    Assert-True ($result.ExitCode -ne 0) "sync_skills must fail-closed on duplicate local_skills names"

    $emptySkillDir = Join-Path $tempRoot "empty-local-skill"
    New-Item -ItemType Directory -Path $emptySkillDir -Force | Out-Null
    $badSyncNoSkillMd = Join-Path $tempRoot "bad-no-skill-md.json"
    Write-Utf8 $badSyncNoSkillMd (@{
        local_skills = @([ordered]@{ name = "empty-local"; source = $emptySkillDir })
    } | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $badSyncNoSkillMd
    Assert-True ($result.ExitCode -ne 0) "sync_skills must fail-closed when local_skill is missing SKILL.md"

    $badSyncTarget = Join-Path $tempRoot "bad-target.json"
    Write-Utf8 $badSyncTarget (@{
        local_skills = @([ordered]@{ name = "local-one"; source = $externalLocalSkillDir; targets = @("bogus-client") })
    } | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $badSyncTarget
    Assert-True ($result.ExitCode -ne 0) "sync_skills must fail-closed on undeclared target client in local_skills"

    $badSyncPlatform = Join-Path $tempRoot "bad-platform.json"
    Write-Utf8 $badSyncPlatform (@{
        local_skills = @([ordered]@{ name = "local-one"; source = $externalLocalSkillDir; platforms = @("macos") })
    } | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules -Command Doctor -Scope Skills -LocalConfigPathOverride $badSyncPlatform
    Assert-True ($result.ExitCode -ne 0) "sync_skills must fail-closed on unsupported platform in local_skills"

    # Doctor GitHub HTTPS proxy Connection: close check (advisory NOTE when unset, OK when set)
    if (Test-Path -LiteralPath $cursorPath) {
        Remove-Item -LiteralPath $cursorPath -Force
    }
    $result = Invoke-SyncRules -Command Sync -Scope Rules
    Assert-True ($result.ExitCode -eq 0) "Sync Rules should restore clean rule targets before Doctor transport test"

    $isolatedGitConfig = Join-Path $tempRoot "isolated.gitconfig"
    Write-Utf8 $isolatedGitConfig "[core]`n`tautocrlf = false`n"
    $savedGitConfigGlobal = [Environment]::GetEnvironmentVariable("GIT_CONFIG_GLOBAL", "Process")
    try {
        [Environment]::SetEnvironmentVariable("GIT_CONFIG_GLOBAL", $isolatedGitConfig, "Process")
        $result = Invoke-SyncRules -Command Doctor -Scope Rules
        Assert-True ($result.ExitCode -eq 0) "Doctor must stay green when http.extraHeader is unset"
        Assert-True ($result.Output.Contains("Git transport: NOTE")) "Doctor must emit advisory NOTE when http.extraHeader lacks Connection: close"

        Write-Utf8 $isolatedGitConfig "[http]`n`textraHeader = Connection: close`n"
        $result = Invoke-SyncRules -Command Doctor -Scope Rules
        Assert-True ($result.ExitCode -eq 0) "Doctor must stay green when http.extraHeader includes Connection: close"
        Assert-True ($result.Output.Contains("Git transport: OK (http.extraHeader includes 'Connection: close')")) "Doctor must report OK when Connection: close is configured"
    } finally {
        [Environment]::SetEnvironmentVariable("GIT_CONFIG_GLOBAL", $savedGitConfigGlobal, "Process")
    }

    Write-Host "Testing isolated local rule projections ($testCount baseline assertions passed)"
    $claudePath = Join-Path $tempRoot "claude\CLAUDE.md"
    $privateCursor = Join-Path $tempRoot "cursor\rules\claude-skills-local-machine-facts.mdc"
    $privateAgy = Join-Path $agyRulesDir "claude-skills-local-machine-facts-01.md"
    $extraAgy = Join-Path $agyRulesDir "claude-skills-local-machine-facts-02.md"
    $facts = Join-Path $tempRoot "private dir\facts.md"
    $targets = @($claudePath, $codexPath, $privateCursor, $privateAgy)
    $manifest.local_rule_targets = @(
        @{client="claude"; mode="managed_block"; path=$claudePath},
        @{client="codex"; mode="managed_block"; path=$codexPath},
        @{client="cursor"; mode="cursor_mdc"; path=($privateCursor.Replace("machine-facts", "{name}"))},
        @{client="antigravity"; mode="antigravity_rules_dir"; path=$agyRulesDir}
    )
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 10)
    $entry = @{name="machine-facts"; source="private dir/facts.md"}
    $config = @{local_rules=@($entry)}
    Write-Utf8 $localConfigPath ($config | ConvertTo-Json -Depth 6)
    Write-Utf8 $claudePath "@skills/global/CLAUDE.md`r`nkeep me`r`n"
    Write-Utf8 $codexPath "before`n<!-- BEGIN claude_skills:global-common -->`nold`n<!-- END claude_skills:global-common -->`nafter`n"
    Write-Utf8 $ethosPath "public-one"
    Write-Utf8 $facts "private-one $cjkRule`n"
    $result = Invoke-SyncRules Sync -DryRun
    Assert-True ($result.ExitCode -eq 0 -and !(Test-Path $privateCursor) -and !(Test-Path $privateAgy)) "Local dry-run: $($result.Output)"
    Assert-True ((Invoke-SyncRules Doctor).ExitCode -eq 1) "Doctor detects missing projections"
    Assert-True ([IO.File]::ReadAllText($codexPath).Contains("global-common")) "previews must not migrate public block"
    $result = Invoke-SyncRules Sync -Scope All
    Assert-True ($result.ExitCode -eq 0) "All should install public and local rules: $($result.Output)"
    foreach ($path in $targets) {
        $text = [IO.File]::ReadAllText($path)
        Assert-True ($text.Contains("private-one $cjkRule") -and !$text.Contains("private dir")) "private body and no path leak in $path"
    }
    Assert-True ([IO.File]::ReadAllText($claudePath).StartsWith("@skills/global/CLAUDE.md`r`nkeep me`r`n")) "Claude import preserved"
    Assert-True ([IO.File]::ReadAllText($codexPath).Contains("public-one")) "public migration and private append in one write"
    Write-Utf8 $facts "private-two $newCjkRule"
    Write-Utf8 $ethosPath "public-two"
    Assert-True ((Invoke-SyncRules Doctor).ExitCode -eq 1) "Doctor detects simultaneous drift"
    $result = Invoke-SyncRules Sync
    Assert-True ($result.ExitCode -eq 0) "Simultaneous updates: $($result.Output)"
    foreach ($path in $targets) {
        $text = [IO.File]::ReadAllText($path)
        Assert-True ($text.Contains("private-two $newCjkRule") -and !$text.Contains("private-one")) "private update in $path"
    }
    $both = [IO.File]::ReadAllText($codexPath)
    Assert-True ($both.Contains("before") -and $both.Contains("after") -and $both.Contains("public-two") -and !$both.Contains("public-one")) "Codex updates both blocks and preserves unrelated lines"
    Assert-True ((Invoke-SyncRules Doctor).ExitCode -eq 0) "Doctor clean after sync"
    $result = Invoke-SyncRules Sync
    Assert-True ($result.ExitCode -eq 0 -and $result.Output.Contains("create/update 0,")) "idempotent: $($result.Output)"
    Write-Utf8 $facts ("## One`n" + ($cjkRule * 1100) + "`n## Two`n" + ($newCjkRule * 1100))
    $result = Invoke-SyncRules Sync -Client antigravity
    Assert-True ($result.ExitCode -eq 0 -and (Test-Path $extraAgy)) "Antigravity CJK split: $($result.Output)"
    foreach ($path in @($privateAgy, $extraAgy)) {
        Assert-True ((Get-Item $path).Length -lt 24000) "full file under 24KB"
    }
    Assert-True ([IO.File]::ReadAllText($codexPath) -ceq $both) "client filter"
    Write-Utf8 $facts ("private-title" + ("a" * 23850))
    $result = Invoke-SyncRules Sync
    Assert-True ($result.ExitCode -ne 0 -and !$result.Output.Contains("private-title")) "oversized full file rejected without body disclosure"
    Write-Utf8 $facts "private-three"
    $config.clients = @{claude=@{enabled=$false}}
    Write-Utf8 $localConfigPath ($config | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules Sync
    Assert-True ($result.ExitCode -eq 0 -and !(Test-Path $extraAgy) -and (Test-Path $agyShard1Path)) "only excess private shards removed"
    Assert-True ([IO.File]::ReadAllText($claudePath).Contains("private-two")) "disabled Claude left alone"
    Write-Utf8 $privateCursor "unmanaged"
    Write-Utf8 $facts "private-four"
    Write-Utf8 $ethosPath "public-four"
    $result = Invoke-SyncRules Sync
    Assert-True ($result.ExitCode -eq 1 -and [IO.File]::ReadAllText($privateCursor) -ceq "unmanaged" -and [IO.File]::ReadAllText($codexPath).Contains("public-two")) "conflicts block all writes"
    Remove-Item -LiteralPath $privateCursor
    Write-Utf8 $facts "<!-- BEGIN claude_skills:global-ethos -->"
    Assert-True ((Invoke-SyncRules Sync).ExitCode -ne 0) "cannot inject a public marker"
    Write-Utf8 $facts "private-four"
    $nested = $both.Replace("public-two", "<!-- BEGIN claude_skills:local-machine-facts -->`npublic-two")
    Write-Utf8 $codexPath $nested
    Assert-True ((Invoke-SyncRules Sync).ExitCode -ne 0 -and [IO.File]::ReadAllText($codexPath) -ceq $nested) "nested blocks never overwritten"
    Remove-Item -LiteralPath $codexPath
    $config.local_rules = @($entry,@{name="extra";source=$facts;targets=@("codex");platforms=@("windows")})
    Write-Utf8 $localConfigPath ($config | ConvertTo-Json -Depth 6)
    $result = Invoke-SyncRules Sync
    $text = [IO.File]::ReadAllText($codexPath)
    Assert-True ($result.ExitCode -eq 0 -and $text.Contains("public-four") -and $text.Contains("local-extra") -and $text.Contains("local-machine-facts")) "compose from missing file: $($result.Output)"
    foreach ($bad in @(
        @{local_rules=@($entry,$entry)}, @{local_rules=$entry},
        @{local_rules=@(@{name="bad";source=$facts;targets=@("unknown")})},
        @{local_rules=@(@{name="bad";source=$facts;platforms=@("macos")})},
        @{local_rules=@(@{name="bad";source=$ethosPath})},
        @{local_rules=@(@{name="bad";source="missing.md"})}
    )) {
        Write-Utf8 $localConfigPath ($bad | ConvertTo-Json -Depth 6)
        Assert-True ((Invoke-SyncRules Sync).ExitCode -ne 0) "invalid local_rules rejected: $($bad | ConvertTo-Json -Depth 6)"
    }
    Assert-True ((Invoke-SyncRules Sync -Scope Skills -DryRun).ExitCode -eq 0) "skills-only ignores missing private rule"
    Write-Utf8 $localConfigPath (@{local_rules=@(
        @{name="disabled"; source="missing.md"; enabled=$false},
        @{name="other"; source="missing.md"; platforms=@("linux")}
    )} | ConvertTo-Json -Depth 6)
    Assert-True ((Invoke-SyncRules Sync).ExitCode -eq 0) "disabled and off-platform rules require no local file"
    Write-Utf8 $localConfigPath "{}"
    Write-Utf8 $ethosPath "public-five"
    $result = Invoke-SyncRules Sync
    $text = [IO.File]::ReadAllText($codexPath)
    Assert-True ($result.ExitCode -eq 0 -and $text.Contains("public-five") -and $text.Contains("private-four")) "removing local_rules leaves former projections untouched"

    Write-Host "PASS: $testCount assertions ($psExe $($PSVersionTable.PSVersion))"
} finally {
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($tempRoot)
    if ($resolvedTempRoot.StartsWith($tempBase, [System.StringComparison]::OrdinalIgnoreCase) -and
        [System.IO.Path]::GetFileName($resolvedTempRoot).StartsWith("claude-skills-sync-rules-")) {
        Remove-TreeSafe -RootDir $resolvedTempRoot
    }
}
