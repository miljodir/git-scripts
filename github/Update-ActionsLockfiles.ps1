#requires -Version 7.0
<#
.SYNOPSIS
Bumps major GitHub Actions versions in local repos, generates .github/workflows/actions.lock
via `gh actions-lock`, and optionally runs `zizmor`.

.DESCRIPTION
Scans local git repositories under -Root whose directory name matches -Prefix
(default: wl-, cp-, terraform-). For each repository containing workflows:
  1. Bumps semver-tagged action `uses:` refs (e.g. actions/checkout@v6 -> @v7) to the
     latest stable major version using cached GitHub release/tag lookups.
     Reusable workflows, local/self-repo actions (./, $/), docker:// images, branch refs,
     and full commit SHAs are left untouched.
  2. With -UnpinToMajor, rewrites specific minor/patch action refs (e.g. actions/checkout@v7.0.1
     or @7.0.1 -> @v7) to their floating major tag when that major tag exists upstream, and
     automatically passes --no-narrow to `gh actions-lock` so the workflow stays on the major tag.
  3. With -AddMissingPermissions, adds a workflow-level `permissions:` block to workflows
     missing both workflow-level and full job-level permissions (skipping pure
     `workflow_call` reusable workflows), inferring common minimal scopes and flagging
     workflows that call reusable workflows or use `GITHUB_TOKEN`/`gh`/`git push` for review.
  4. With -ZizmorFix, runs `zizmor --fix=safe` before locking.
  5. Runs `gh actions-lock --no-interactive` (narrowing major refs like @v7 to full
     semver tags like @v7.0.1 unless -NoNarrow or -UnpinToMajor is set, and writing
     .github/workflows/actions.lock), then verifies with `gh actions-lock --verify --no-interactive`.
  6. With -RunZizmor, audits remaining findings (e.g. reusable workflows or composite
     actions that actions.lock does not yet cover).

Does not clone, commit, push, or create pull requests.

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -WhatIf

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -UnpinToMajor -AddMissingPermissions -RunZizmor

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -RepoFilter '^wl-example' -AddMissingPermissions -ZizmorFix -RunZizmor
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]] $Root = @('.'),

    [string[]] $Prefix = @('wl-', 'cp-', 'terraform-'),

    [string] $RepoFilter,

    [string[]] $Exclude = @(),

    [switch] $SkipMajorBump,

    [switch] $UnpinToMajor,

    [switch] $AddMissingPermissions,

    [switch] $NoNarrow,

    [switch] $RunZizmor,

    [switch] $ZizmorFix
)

$ErrorActionPreference = 'Stop'

# Matches workflow `uses:` lines referencing a semver tag like @v6, @v7.0.1, or @7.0.1.
$script:UsesTagRegex = [regex]::new(
    '(?m)^(?<prefix>[ \t]*(?:-[ \t]*)?uses:[ \t]*(?<quote>[''"]?))(?<action>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]+)?)@(?<ref>(?:v(?<major>\d+)(?:\.\d+){0,2}|(?<major>\d+)\.\d+(?:\.\d+)?))(?<suffix>\k<quote>(?:[ \t]+#[^\r\n]*)?)(?=\r?$)'
)

$script:LatestMajorCache = @{}
$script:TagExistsCache = @{}

function Assert-Prerequisites {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'Git (`git`) is required.'
    }
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw 'GitHub CLI (`gh`) is required.'
    }
    $extensions = gh extension list 2>$null
    if ($LASTEXITCODE -ne 0 -or -not ($extensions -match '\bactions-lock\b')) {
        throw 'GitHub CLI extension `gh actions-lock` is required. Install with: gh extension install github/gh-actions-lock'
    }
    if (($RunZizmor -or $ZizmorFix) -and -not (Get-Command zizmor -ErrorAction SilentlyContinue)) {
        throw 'zizmor is not installed or not on PATH. Install with: winget install --id zizmor.zizmor -e (or pipx/cargo install zizmor).'
    }
}

function Get-LatestStableMajorVersion {
    param([Parameter(Mandatory)][string] $RepoSlug)

    $key = $RepoSlug.ToLowerInvariant()
    if ($script:LatestMajorCache.ContainsKey($key)) {
        return $script:LatestMajorCache[$key]
    }

    $major = $null

    # Inspect recent non-draft, non-prerelease GitHub Releases and pick the highest semver major.
    # Avoid /releases/latest because a backport patch (e.g. v2.3.2 published after v3.1.1) becomes "latest".
    $releaseTags = gh api "repos/$RepoSlug/releases?per_page=100" --jq '.[] | select(.draft == false and .prerelease == false) | .tag_name' 2>$null
    if ($LASTEXITCODE -eq 0 -and $releaseTags) {
        $majors = foreach ($t in @($releaseTags)) {
            if ($t -match '^v(\d+)(?:\.\d+){0,2}$') { [int]$Matches[1] }
        }
        if ($majors) {
            $major = ($majors | Measure-Object -Maximum).Maximum
        }
    }

    if ($null -eq $major) {
        # Fallback for action repos that publish tags without GitHub Releases.
        $tags = gh api "repos/$RepoSlug/tags?per_page=100" --jq '.[].name' 2>$null
        if ($LASTEXITCODE -eq 0 -and $tags) {
            $majors = foreach ($t in @($tags)) {
                if ($t -match '^v(\d+)(?:\.\d+){0,2}$') { [int]$Matches[1] }
            }
            if ($majors) {
                $major = ($majors | Measure-Object -Maximum).Maximum
            }
        }
    }

    $script:LatestMajorCache[$key] = $major
    return $major
}

function Update-WorkflowMajorVersions {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode
    )

    $workflowDir = Join-Path $RepoPath '.github\workflows'
    $files = Get-ChildItem -LiteralPath $workflowDir -File |
        Where-Object { $_.Extension -in @('.yml', '.yaml') }

    $bumps = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $content = [IO.File]::ReadAllText($file.FullName)

        $updated = $script:UsesTagRegex.Replace($content, {
            param($m)
            $action = $m.Groups['action'].Value
            # Never touch reusable workflow calls (actions.lock does not lock them, and tags may be custom).
            if ($action -match '/\.github/workflows/') {
                return $m.Value
            }

            $segments = $action.Split('/')
            $repoSlug = "$($segments[0])/$($segments[1])"
            $currentRef = $m.Groups['ref'].Value
            $currentMajor = [int]$m.Groups['major'].Value

            $latestMajor = Get-LatestStableMajorVersion -RepoSlug $repoSlug
            if ($null -eq $latestMajor -or $latestMajor -le $currentMajor) {
                return $m.Value
            }

            $targetRef = "v$latestMajor"
            $bumps.Add([pscustomobject]@{
                File   = $file.Name
                Action = $action
                From   = $currentRef
                To     = $targetRef
            })
            return "$($m.Groups['prefix'].Value)$action@$targetRef$($m.Groups['suffix'].Value)"
        })

        if ($updated -ne $content -and -not $WhatIfMode) {
            [IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
        }
    }

    return $bumps.ToArray()
}

function Test-ActionTagExists {
    param(
        [Parameter(Mandatory)][string] $RepoSlug,
        [Parameter(Mandatory)][string] $TagName
    )

    $key = "$($RepoSlug.ToLowerInvariant())@$TagName"
    if ($script:TagExistsCache.ContainsKey($key)) {
        return $script:TagExistsCache[$key]
    }

    # Check exact tag ref (git/ref returns an array on prefix match, so require an object matching refs/tags/<TagName>).
    $ref = gh api "repos/$RepoSlug/git/ref/tags/$TagName" --jq 'if type == "object" then .ref else empty end' 2>$null
    $exists = ($LASTEXITCODE -eq 0 -and $ref -eq "refs/tags/$TagName")

    $script:TagExistsCache[$key] = $exists
    return $exists
}

function Update-WorkflowToMajorRefs {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode,
        [System.Collections.Generic.HashSet[string]] $AlreadyBumped
    )

    $workflowDir = Join-Path $RepoPath '.github\workflows'
    $files = Get-ChildItem -LiteralPath $workflowDir -File |
        Where-Object { $_.Extension -in @('.yml', '.yaml') }

    $unpinned = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $content = [IO.File]::ReadAllText($file.FullName)

        $updated = $script:UsesTagRegex.Replace($content, {
            param($m)
            $action = $m.Groups['action'].Value
            if ($action -match '/\.github/workflows/') {
                return $m.Value
            }

            $currentRef = $m.Groups['ref'].Value
            # Already a major-only tag (e.g. v7).
            if ($currentRef -notmatch '\.') {
                return $m.Value
            }
            if ($AlreadyBumped -and $AlreadyBumped.Contains("$($file.Name)|$action|$currentRef")) {
                return $m.Value
            }

            $segments = $action.Split('/')
            $repoSlug = "$($segments[0])/$($segments[1])"
            $major = $m.Groups['major'].Value

            $targetRef = $null
            foreach ($candidate in @("v$major", "$major")) {
                if (Test-ActionTagExists -RepoSlug $repoSlug -TagName $candidate) {
                    $targetRef = $candidate
                    break
                }
            }

            if ($null -eq $targetRef) {
                Write-Warning "$($file.Name): keeping $action@$currentRef (no floating major tag v$major or $major found upstream)."
                return $m.Value
            }

            $unpinned.Add([pscustomobject]@{
                File   = $file.Name
                Action = $action
                From   = $currentRef
                To     = $targetRef
            })
            return "$($m.Groups['prefix'].Value)$action@$targetRef$($m.Groups['suffix'].Value)"
        })

        if ($updated -ne $content -and -not $WhatIfMode) {
            [IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
        }
    }

    return $unpinned.ToArray()
}

function Test-IsOnlyWorkflowCall {
    param([Parameter(Mandatory)][string] $Content)

    if ($Content -match '(?m)^on:\s*workflow_call\s*(?:#.*)?$' -or
        $Content -match '(?m)^on:\s*\[\s*workflow_call\s*\]\s*(?:#.*)?$') {
        return $true
    }

    $onMatch = [regex]::Match($Content, '(?ms)^on:\s*(?:#[^\r\n]*)?\r?\n(?<body>(?:[ \t]+[^\r\n]*\r?\n|\r?\n)*)')
    if (-not $onMatch.Success) { return $false }

    $body = $onMatch.Groups['body'].Value
    $lines = $body -split '\r?\n' | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }
    if ($lines.Count -eq 0) { return $false }

    $minIndent = ($lines | ForEach-Object { ([regex]::Match($_, '^[ \t]+')).Length } | Measure-Object -Minimum).Minimum
    $triggerKeys = foreach ($line in $lines) {
        if ($line -match "^[ \t]{$minIndent}([A-Za-z0-9_-]+)\s*:") { $Matches[1] }
        elseif ($line -match "^[ \t]{$minIndent}-\s*([A-Za-z0-9_-]+)") { $Matches[1] }
    }
    $unique = @($triggerKeys | Select-Object -Unique)
    return ($unique.Count -eq 1 -and $unique[0] -eq 'workflow_call')
}

function Get-WorkflowJobPermissionsInfo {
    param([Parameter(Mandatory)][string] $Content)

    $jobsMatch = [regex]::Match($Content, '(?ms)^jobs:\s*(?:#[^\r\n]*)?\r?\n(?<body>.*)$')
    if (-not $jobsMatch.Success) {
        return [pscustomobject]@{ JobCount = 0; AllJobsHavePermissions = $false }
    }

    $jobLines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($jobsMatch.Groups['body'].Value -split '\r?\n')) {
        # Stop if another top-level key starts at column 0.
        if ($line -match '^[A-Za-z0-9_-]+\s*:') { break }
        $jobLines.Add($line)
    }

    $nonEmpty = @($jobLines | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' })
    if ($nonEmpty.Count -eq 0) {
        return [pscustomobject]@{ JobCount = 0; AllJobsHavePermissions = $false }
    }

    $jobIndent = ($nonEmpty | ForEach-Object { ([regex]::Match($_, '^[ \t]+')).Length } | Measure-Object -Minimum).Minimum
    $jobs = [System.Collections.Generic.List[bool]]::new()
    $currentHasPerms = $false
    $inJob = $false

    foreach ($line in $jobLines) {
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        $indent = ([regex]::Match($line, '^[ \t]*')).Length
        if ($indent -eq $jobIndent -and $line -match '^[ \t]+[A-Za-z0-9_.-]+\s*:') {
            if ($inJob) { $jobs.Add($currentHasPerms) }
            $inJob = $true
            $currentHasPerms = $false
        }
        elseif ($inJob -and $indent -gt $jobIndent -and $line -match '^[ \t]+permissions\s*:') {
            # Match job-level permissions (first indentation level inside the job, not nested inside steps).
            $propIndent = $indent
            if ($propIndent -le ($jobIndent + 4)) {
                $currentHasPerms = $true
            }
        }
    }
    if ($inJob) { $jobs.Add($currentHasPerms) }

    return [pscustomobject]@{
        JobCount               = $jobs.Count
        AllJobsHavePermissions = ($jobs.Count -gt 0 -and -not ($jobs -contains $false))
    }
}

function Add-MissingWorkflowPermissions {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode
    )

    $workflowDir = Join-Path $RepoPath '.github\workflows'
    $files = Get-ChildItem -LiteralPath $workflowDir -File |
        Where-Object { $_.Extension -in @('.yml', '.yaml') }

    $changes = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $content = [IO.File]::ReadAllText($file.FullName)

        # Already has top-level permissions, no jobs block, pure reusable workflow, or every job sets permissions.
        if ($content -match '(?m)^permissions\s*:') { continue }
        if ($content -notmatch '(?m)^jobs\s*:') { continue }
        if (Test-IsOnlyWorkflowCall -Content $content) { continue }

        $jobInfo = Get-WorkflowJobPermissionsInfo -Content $content
        if ($jobInfo.AllJobsHavePermissions) { continue }

        $perms = [ordered]@{}
        if ($content -match '(?i)uses:\s*[''"]?actions/checkout@') {
            $perms['contents'] = 'read'
        }
        if ($content -match '(?i)uses:\s*[''"]?(azure/login|aws-actions/configure-aws-credentials|google-github-actions/auth)@') {
            $perms['id-token'] = 'write'
        }
        if ($content -match '(?i)uses:\s*[''"]?github/codeql-action/(analyze|upload-sarif)@') {
            if (-not $perms.Contains('contents')) { $perms['contents'] = 'read' }
            $perms['actions'] = 'read'
            $perms['security-events'] = 'write'
        }
        if ($content -match '(?i)uses:\s*[''"]?actions/attest-build-provenance@') {
            $perms['id-token'] = 'write'
            $perms['attestations'] = 'write'
        }
        if ($content -match '(?i)uses:\s*[''"]?peter-evans/create-pull-request@') {
            $perms['contents'] = 'write'
            $perms['pull-requests'] = 'write'
        }
        if ($content -match '(?i)uses:\s*[''"]?actions/deploy-pages@') {
            $perms['pages'] = 'write'
            $perms['id-token'] = 'write'
        }

        $reviewReasons = [System.Collections.Generic.List[string]]::new()
        if ($content -match '(?i)uses:\s*[''"]?[^''"\r\n]+/\.github/workflows/') {
            $reviewReasons.Add('calls reusable workflow')
        }
        if ($content -match '(?i)\b(GITHUB_TOKEN|github\.token)\b') {
            $reviewReasons.Add('uses GITHUB_TOKEN')
        }
        if ($content -match '(?m)\bgh\s+(pr|issue|release|api|repo|workflow|run)\b|\bgit\s+push\b') {
            $reviewReasons.Add('runs gh/git push')
        }
        if ($content -match '(?i)uses:\s*[''"]?actions/github-script@') {
            $reviewReasons.Add('uses actions/github-script')
        }
        if ($jobInfo.JobCount -gt 1 -and ($perms.Values -contains 'write')) {
            $reviewReasons.Add('multi-job workflow with write scope (consider job-level permissions)')
        }

        $eol = if ($content -match "`r`n") { "`r`n" } else { "`n" }
        $permBlock = if ($perms.Count -eq 0) {
            "permissions: {}$eol$eol"
        }
        else {
            $lines = @('permissions:')
            foreach ($k in $perms.Keys) {
                $lines += "  ${k}: $($perms[$k])"
            }
            ($lines -join $eol) + "$eol$eol"
        }

        $updated = [regex]::Replace($content, '(?m)^jobs\s*:', {
            param($m)
            return $permBlock + $m.Value
        }, 1)

        if ($updated -ne $content -and -not $WhatIfMode) {
            [IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
        }

        if ($reviewReasons.Count -gt 0) {
            Write-Warning "$($file.Name): added inferred permissions; review recommended ($($reviewReasons -join '; '))."
        }

        $changes.Add([pscustomobject]@{
            File          = $file.Name
            Permissions   = if ($perms.Count -eq 0) { '{}' } else { ($perms.Keys | ForEach-Object { "${_}:$($perms[$_])" }) -join ', ' }
            ReviewReasons = $reviewReasons.ToArray()
        })
    }

    return $changes.ToArray()
}

function Get-LocalRepositories {
    $escapedPrefixes = $Prefix | ForEach-Object { [regex]::Escape($_) }
    $prefixPattern = '^(' + ($escapedPrefixes -join '|') + ')'

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    $repos = foreach ($r in $Root) {
        if (-not (Test-Path -LiteralPath $r -PathType Container)) {
            Write-Warning "Root path '$r' does not exist; skipping."
            continue
        }
        # Support repos directly under $Root or one subdirectory deeper.
        $candidates = @(Get-ChildItem -LiteralPath $r -Directory)
        foreach ($dir in $candidates) {
            $toCheck = if (Test-Path -LiteralPath (Join-Path $dir.FullName '.git')) {
                @($dir)
            }
            else {
                @(Get-ChildItem -LiteralPath $dir.FullName -Directory -ErrorAction SilentlyContinue |
                    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') })
            }

            foreach ($repoDir in $toCheck) {
                if ($repoDir.Name -notmatch $prefixPattern) { continue }
                if ($RepoFilter -and $repoDir.Name -notmatch $RepoFilter) { continue }
                if ($repoDir.Name -in $Exclude) { continue }
                if ($seen.Add($repoDir.FullName)) {
                    $repoDir
                }
            }
        }
    }

    return $repos | Sort-Object Name
}

function Invoke-RepoUpdate {
    param([Parameter(Mandatory)][IO.DirectoryInfo] $RepoDir)

    $workflowDir = Join-Path $RepoDir.FullName '.github\workflows'
    $workflowFiles = if (Test-Path -LiteralPath $workflowDir -PathType Container) {
        @(Get-ChildItem -LiteralPath $workflowDir -File | Where-Object { $_.Extension -in @('.yml', '.yaml') })
    } else { @() }

    if ($workflowFiles.Count -eq 0) {
        return [pscustomobject]@{
            Repository        = $RepoDir.Name
            Status            = 'Skipped (no workflows)'
            Bumps             = 0
            Unpinned          = 0
            PermissionsAdded  = 0
            PermissionsReview = $null
            LockfileValid     = $null
            ZizmorFindings    = $null
            Error             = $null
        }
    }

    $whatIfMode = [bool]$WhatIfPreference
    $bumps = @()
    if (-not $SkipMajorBump) {
        $bumps = @(Update-WorkflowMajorVersions -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode)
    }

    $unpinned = @()
    if ($UnpinToMajor) {
        $bumpedSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($b in $bumps) { [void]$bumpedSet.Add("$($b.File)|$($b.Action)|$($b.From)") }
        $unpinned = @(Update-WorkflowToMajorRefs -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode -AlreadyBumped:$bumpedSet)
    }

    $permChanges = @()
    if ($AddMissingPermissions) {
        $permChanges = @(Add-MissingWorkflowPermissions -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode)
    }
    $permReviewFiles = @($permChanges | Where-Object { $_.ReviewReasons.Count -gt 0 } | ForEach-Object { $_.File })

    $zizmorFindings = $null
    $lockValid = $null

    Push-Location -LiteralPath $RepoDir.FullName
    try {
        if ($ZizmorFix -and -not $whatIfMode -and $PSCmdlet.ShouldProcess($RepoDir.Name, 'Run zizmor --fix=safe')) {
            zizmor --fix=safe --collect=workflows,actions . 2>&1 | Out-Null
        }

        if ($whatIfMode) {
            $lockJson = gh actions-lock --no-fix --no-interactive --json=valid,findings 2>$null
            if ($lockJson) {
                $parsed = $lockJson | ConvertFrom-Json -ErrorAction SilentlyContinue
                $lockValid = $parsed.valid
            }
        }
        elseif ($PSCmdlet.ShouldProcess($RepoDir.Name, 'Generate and verify .github/workflows/actions.lock')) {
            $lockArgs = @('actions-lock', '--no-interactive')
            if ($NoNarrow -or $UnpinToMajor) { $lockArgs += '--no-narrow' }

            $lockOutput = & gh @lockArgs 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "gh actions-lock failed: $($lockOutput -join ' ')"
            }

            $verifyOutput = gh actions-lock --verify --no-interactive 2>&1
            $lockValid = ($LASTEXITCODE -eq 0)
            if (-not $lockValid) {
                throw "gh actions-lock --verify failed: $($verifyOutput -join ' ')"
            }
        }

        if ($RunZizmor) {
            $zOut = zizmor --format=json --collect=workflows,actions . 2>$null
            if ($zOut) {
                try {
                    $zizmorFindings = @($zOut | ConvertFrom-Json).Count
                }
                catch {
                    $zizmorFindings = -1
                }
            }
            else {
                $zizmorFindings = 0
            }
        }

        $status = if ($whatIfMode) {
            'WhatIf'
        }
        elseif (git status --porcelain -- .github) {
            'Updated'
        }
        else {
            'Unchanged'
        }

        return [pscustomobject]@{
            Repository        = $RepoDir.Name
            Status            = $status
            Bumps             = $bumps.Count
            Unpinned          = $unpinned.Count
            PermissionsAdded  = $permChanges.Count
            PermissionsReview = if ($permReviewFiles.Count -gt 0) { $permReviewFiles -join ', ' } else { $null }
            LockfileValid     = $lockValid
            ZizmorFindings    = $zizmorFindings
            Error             = $null
        }
    }
    finally {
        Pop-Location
    }
}

Assert-Prerequisites

$targets = @(Get-LocalRepositories)
Write-Host "Found $($targets.Count) matching local repository(ies)." -ForegroundColor Cyan

foreach ($repoDir in $targets) {
    Write-Host "Processing $($repoDir.Name)..." -ForegroundColor DarkGray
    try {
        Invoke-RepoUpdate -RepoDir $repoDir
    }
    catch {
        [pscustomobject]@{
            Repository        = $repoDir.Name
            Status            = 'Failed'
            Bumps             = $null
            Unpinned          = $null
            PermissionsAdded  = $null
            PermissionsReview = $null
            LockfileValid     = $null
            ZizmorFindings    = $null
            Error             = $_.Exception.Message
        }
    }
}
