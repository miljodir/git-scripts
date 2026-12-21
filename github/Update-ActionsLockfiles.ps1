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
  2. With -ZizmorFix, runs `zizmor --fix=safe` before locking.
  3. Runs `gh actions-lock --no-interactive` (narrowing major refs like @v7 to full
     semver tags like @v7.0.1 and writing .github/workflows/actions.lock), then verifies
     with `gh actions-lock --verify --no-interactive`.
  4. With -RunZizmor, audits remaining findings (e.g. reusable workflows or composite
     actions that actions.lock does not yet cover).

Does not clone, commit, push, or create pull requests.

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -WhatIf

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -RunZizmor

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -RepoFilter '^wl-example' -ZizmorFix -RunZizmor
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]] $Root = @('.'),

    [string[]] $Prefix = @('wl-', 'cp-', 'terraform-'),

    [string] $RepoFilter,

    [string[]] $Exclude = @(),

    [switch] $SkipMajorBump,

    [switch] $NoNarrow,

    [switch] $RunZizmor,

    [switch] $ZizmorFix
)

$ErrorActionPreference = 'Stop'

# Matches workflow `uses:` lines referencing a semver tag like @v6 or @v6.1.0.
$script:UsesTagRegex = [regex]::new(
    '(?m)^(?<prefix>[ \t]*(?:-[ \t]*)?uses:[ \t]*(?<quote>[''"]?))(?<action>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]+)?)@(?<ref>v(?<major>\d+)(?:\.\d+){0,2})(?<suffix>\k<quote>(?:[ \t]+#[^\r\n]*)?)(?=\r?$)'
)

$script:LatestMajorCache = @{}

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
            Repository     = $RepoDir.Name
            Status         = 'Skipped (no workflows)'
            Bumps          = 0
            LockfileValid  = $null
            ZizmorFindings = $null
            Error          = $null
        }
    }

    $whatIfMode = [bool]$WhatIfPreference
    $bumps = @()
    if (-not $SkipMajorBump) {
        $bumps = @(Update-WorkflowMajorVersions -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode)
    }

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
            if ($NoNarrow) { $lockArgs += '--no-narrow' }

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
            Repository     = $RepoDir.Name
            Status         = $status
            Bumps          = $bumps.Count
            LockfileValid  = $lockValid
            ZizmorFindings = $zizmorFindings
            Error          = $null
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
            Repository     = $repoDir.Name
            Status         = 'Failed'
            Bumps          = $null
            LockfileValid  = $null
            ZizmorFindings = $null
            Error          = $_.Exception.Message
        }
    }
}
