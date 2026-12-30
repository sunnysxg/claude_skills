# Dot-sourced by deploy_skills.ps1 only for a board deployment with a previous release.
# The public commit pins a local receipt, never a patch, command or filesystem path.
function Get-HandoffDigest($Content) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Content)).Replace("-", "") }
    finally { $sha.Dispose() }
}

function Get-LocalSkillHandoff {
    $metaPath = Join-Path $previousLinkTarget ".deploy-meta.json"
    if (-not (Test-Path -LiteralPath $metaPath -PathType Leaf)) { return }
    $old = [IO.File]::ReadAllText($metaPath) | ConvertFrom-Json
    if ($old.commit -cnotmatch '^[0-9a-f]{40}$') { throw "Invalid active release commit" }
    if ($old.commit -eq $fullSha) {
        # Retry after a switch, including a merge commit whose own message has no trailer.
        $ticket = Get-ObjectProperty $old "handoff"
        if ($ticket -and $old.localSkillsHash -eq $fingerprint.Hash) {
            Assert-HandoffBundle $resolvedLinkPath $fingerprint.Hash
            return
        }
    } else {
        $log = Invoke-GitUtf8Capture $resolvedRepoRoot @("log", "--format=%(trailers:key=Local-Skill-Handoff,valueonly)", "$($old.commit)..$fullSha")
        if ($log.ExitCode -ne 0) { throw "Cannot identify pending local skill handoffs" }
        $ticket = $log.StdOut.Trim()
    }
    if (-not $ticket) { return }
    if ($ticket -cnotmatch '^([1-9][0-9]*) ([a-f0-9]{64})$') { throw "Expected exactly one local skill handoff" }
    $card = $Matches[1]
    $digest = $Matches[2]
    $data = $env:CODEX_TASKBOARD_DATA_DIR
    if (-not $data) { $data = Join-Path $HOME ".taskboard\data" }
    $artifacts = Join-Path $data "artifacts\claude-skills"
    $receipt = Join-Path $artifacts "claudeskills_$card\local-skill.json"
    $bytes = [IO.File]::ReadAllBytes($receipt)
    if ((Get-HandoffDigest $bytes) -ne $digest) { throw "Local skill receipt digest mismatch" }
    $plan = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    if ($plan -isnot [pscustomobject] -or $plan.name -isnot [string] -or
        $plan.name -cnotmatch '^[a-z0-9][a-z0-9-]{0,63}$' -or
        ($plan.offlineTests -isnot [long] -and $plan.offlineTests -isnot [int]) -or $plan.offlineTests -lt 0 -or
        ($plan.patchCard -isnot [long] -and $plan.patchCard -isnot [int]) -or
        $plan.before -isnot [string] -or $plan.after -isnot [string] -or $plan.patchHash -isnot [string] -or
        $plan.patchCard -cnotmatch '^[1-9][0-9]*$' -or $plan.reverse -isnot [bool] -or
        $plan.before -cnotmatch '^[a-f0-9]{64}$' -or $plan.after -cnotmatch '^[a-f0-9]{64}$' -or
        $plan.patchHash -cnotmatch '^[a-f0-9]{64}$' -or $plan.before -eq $plan.after) {
        throw "Invalid local skill receipt"
    }
    $name = $plan.name
    $root = Join-Path (Split-Path -Parent $resolvedRuntimeRoot) "local-skills"
    $source = Join-Path $root $name
    $active = @($activeLocalSkills | Where-Object { $_.Name -ceq $name })
    if ($interrupted -and ($interrupted.Name -cne $name -or -not (Test-SamePath $interrupted.Source $source) -or
        $old.commit -ne $fullSha -or $old.localSkillsHash -ne $plan.after -or $fingerprint.Hash -ne $plan.before)) {
        throw "Interrupted handoff does not match current release"
    }
    $inputDir = if ($interrupted) { $interrupted.Pending } else { $source }
    if ($SkipSync -or $active.Count -ne 1 -or -not (Test-SamePath $active[0].SourcePath $inputDir) -or
        -not (Test-SamePath $resolvedLocalConfigPath (Join-Path $resolvedRuntimeRoot "sync.local.json")) -or
        -not (Test-SamePath (Split-Path -Parent $previousLinkTarget) $releasesDir)) {
        throw "Handoff requires an enabled managed private source, previous snapshot and full sync"
    }
    Assert-SafeManagedPath $source "private source" $resolvedRepoRoot
    foreach ($path in @($root, $inputDir, $previousLinkTarget, $resolvedRuntimeRoot)) {
        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Handoff refuses redirected directories"
        }
    }
    if ($fingerprint.Hash -notin @($plan.before, $plan.after) -or
        $old.localSkillsHash -notin @($plan.before, $plan.after)) { throw "Private source or active release drifted" }
    [void](Get-LocalSkillRegularFiles $inputDir -RequirePlainTree)
    Assert-HandoffBundle $previousLinkTarget $old.localSkillsHash
    $patch = Join-Path $artifacts "claudeskills_$($plan.patchCard)\$name-$($plan.patchCard).patch"
    if ((Get-HandoffDigest ([IO.File]::ReadAllBytes($patch))) -ne $plan.patchHash) {
        throw "Private patch digest mismatch"
    }
    if ($interrupted -and -not $DryRun) {
        [IO.Directory]::Move($inputDir, $source)
        $active[0].SourcePath = $source
    }
    return [pscustomobject]@{
        Ticket = $ticket; Name = $name; Source = $source; Patch = $patch; PatchHash = $plan.patchHash
        Before = $plan.before; After = $plan.after; Reverse = $plan.reverse; OfflineTests = $plan.offlineTests
    }
}

function Assert-HandoffBundle($Root, $Expected) {
    $skills = foreach ($skill in $activeLocalSkills) {
        $dir = Join-Path $Root $skill.Name
        [void](Get-LocalSkillRegularFiles $dir -RequirePlainTree)
        [pscustomobject]@{ Name = $skill.Name; SourcePath = $dir }
    }
    if ((Get-LocalSkillsFingerprint $skills).Hash -ne $Expected) { throw "Private bundle mismatch at $Root" }
}

function Invoke-LocalSkillPatch($Directory) {
    # Hold a read lock across verification and apply. Git only sees a disposable staging copy.
    $lock = [IO.File]::OpenRead($handoff.Patch)
    try {
        if ((Get-HandoffDigest $lock) -ne $handoff.PatchHash) {
            throw "Private patch changed"
        }
        $options = @("-c", "core.autocrlf=false", "-c", "core.whitespace=cr-at-eol", "apply")
        $forward = $options
        $backward = $options + "--check"
        if ($handoff.Reverse) { $forward += "-R" } else { $backward += "-R" }
        $apply = Invoke-GitUtf8Capture $Directory ($forward + $handoff.Patch)
        if ($apply.ExitCode -ne 0) { throw "Private patch failed to apply in staging" }
        $undo = Invoke-GitUtf8Capture $Directory ($backward + $handoff.Patch)
        if ($undo.ExitCode -ne 0) { throw "Private patch is not reversible" }
    } finally { $lock.Dispose() }
}

function Assert-ReplacementBundle($Directory, $Expected) {
    [void](Get-LocalSkillRegularFiles $Directory -RequirePlainTree)
    $skills = foreach ($skill in $activeLocalSkills) {
        if ($skill.Name -eq $handoff.Name) { [pscustomobject]@{ Name = $skill.Name; SourcePath = $Directory } }
        else { $skill }
    }
    if ((Get-LocalSkillsFingerprint $skills).Hash -ne $Expected) { throw "Private replacement bundle mismatch" }
}

function Test-PublishedLocalSkill {
    # Only run the fixed offline suite from the digest-verified entry. No shell commands in receipts.
    if ($handoff.OfflineTests -eq 0) { return }
    $scripts = Join-Path $resolvedLinkPath "$($handoff.Name)\scripts"
    $runner = @'
import sys, unittest
suite = unittest.defaultTestLoader.discover(sys.argv[1])
if suite.countTestCases() != int(sys.argv[2]):
    sys.exit('Unexpected number of private regression tests')
result = unittest.TextTestRunner().run(suite)
sys.exit(0 if result.wasSuccessful() and not result.skipped else 1)
'@
    & python -I -B -S -c $runner $scripts $handoff.OfflineTests
    if ($LASTEXITCODE -ne 0) { throw "Published private skill failed offline regression" }
}

function Complete-LocalSkillHandoff {
    $source = $handoff.Source
    $name = $handoff.Name
    $next = Join-Path $resolvedRuntimeRoot (".next-" + [guid]::NewGuid().ToString("N"))
    $pending = Join-Path $resolvedRuntimeRoot ".pending-$name-$fullSha"
    $backup = Join-Path $resolvedRuntimeRoot (".previous-$name-" + [guid]::NewGuid().ToString("N"))
    $switchStarted = $false
    try {
        if ($fingerprint.Hash -eq $handoff.Before) {
            # Copy only regular snapshot files. Do not change attributes in the release.
            foreach ($file in (Get-LocalSkillRegularFiles (Join-Path $releaseDir $name))) {
                $dest = Join-Path $next $file.RelPath
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
                [IO.File]::Copy($file.FullPath, $dest)
                [IO.File]::SetAttributes($dest, [IO.FileAttributes]::Normal)
            }
            Assert-ReplacementBundle $next $handoff.After
        }
        if ((Get-LocalSkillsFingerprint $activeLocalSkills).Hash -ne $fingerprint.Hash) { throw "Private source drifted before switch" }
        $switchStarted = $true
        Switch-Snapshot
        & (Join-Path $resolvedLinkPath "scripts\sync_skills.ps1") -Command Doctor -Scope All -LocalConfigPath $resolvedLocalConfigPath
        if ($LASTEXITCODE -ne 0) { throw "Handoff Doctor failed" }
        Assert-HandoffBundle $resolvedLinkPath $handoff.After
        Test-PublishedLocalSkill
        Assert-HandoffBundle $resolvedLinkPath $handoff.After
        if ((Get-LocalSkillsFingerprint $activeLocalSkills).Hash -ne $fingerprint.Hash) { throw "Private source drifted during sync" }
        if ($fingerprint.Hash -eq $handoff.Before) {
            [IO.Directory]::Move($source, $pending)
            try {
                # Validate the displaced directory once more, including edits racing the rename.
                Assert-ReplacementBundle $pending $handoff.Before
                [IO.Directory]::Move($next, $source)
            } catch {
                [IO.Directory]::Move($pending, $source)
                throw
            }
            try { [IO.Directory]::Move($pending, $backup) }
            catch {
                $backup = $pending
                Write-Warning "Could not rename the retained backup: $($_.Exception.Message)"
            }
            Write-Host "[handoff] previous private source retained at $backup"
        }
        if ((Get-LocalSkillsFingerprint $activeLocalSkills).Hash -ne $handoff.After) { throw "Private source failed readback" }
        Write-Host "[handoff] source, active entry and clients verified: $releaseId $localSkillsHash"
    } catch {
        if ($switchStarted -and -not (Test-SamePath $previousLinkTarget $releaseDir)) {
            $current = Get-LinkTarget (Get-Item -LiteralPath $resolvedLinkPath -Force)
            if ($current -and (Test-SamePath $current $releaseDir)) {
                Remove-ExistingLink $resolvedLinkPath
                New-Item -ItemType Junction -Path $resolvedLinkPath -Target $previousLinkTarget | Out-Null
                & (Join-Path $previousLinkTarget "scripts\sync_skills.ps1") -Command Sync -Scope All -RepairLinks -LocalConfigPath $resolvedLocalConfigPath -LegacySourcePaths $legacyPaths
                if ($LASTEXITCODE -ne 0) { throw "Handoff failed and previous client sync failed: $_" }
            }
        }
        throw
    } finally {
        if ([IO.Directory]::Exists($next)) { [IO.Directory]::Delete($next, $true) }
    }
}
