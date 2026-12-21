<#
.SYNOPSIS
Bumps major GitHub Actions versions in local repos, generates .github/workflows/actions.lock
via `gh actions-lock`, and optionally runs `zizmor`.

.DESCRIPTION
Scans local git repositories under -Root (all repos by default; narrow with -Prefix,
-RepoFilter, or -Exclude). For each repository containing workflows:
  1. Bumps semver-tagged action `uses:` refs (e.g. actions/checkout@v6 -> @v7) across
     .github/workflows/*.y*ml and .github/actions/**/action.y*ml to the latest stable
     major version using cached GitHub release/tag lookups. Reusable workflows, local/self-repo
     actions (./, $/), docker:// images, branch refs, and full commit SHAs are left untouched.
  2. With -UnpinToMajor, rewrites specific minor/patch action refs (e.g. actions/checkout@v7.0.1
     or @7.0.1 -> @v7) and inline SHA pins with semver tag comments (e.g. @<sha> # v4.0.1 -> @v4)
     across workflows and composite actions (.github/actions/**/action.y*ml) to their actively
     maintained floating major tag (verifying the major tag points to the latest semver release
     in that major, or falling back to the exact verified tag for SHA pins when no maintained
     major tag exists). Automatically passes --no-narrow to `gh actions-lock` so workflows
     stay on readable tags while commit SHAs live in actions.lock.
  3. With -AddMissingPermissions, adds least-privilege `permissions:` blocks to workflows
     missing both workflow-level and full job-level permissions (skipping pure
     `workflow_call` reusable workflows), inspecting called local/remote reusable workflows
     via `gh api` to merge their required scopes, placing `permissions: {}` at top level
     with per-job scopes on multi-job workflows needing write access, and flagging
     unresolvable templates or `GITHUB_TOKEN`/`gh`/`git push` usage for review.
  4. With -FixExcessivePermissions, tightens multi-job workflows that declare top-level
     write scopes by replacing top-level `permissions:` with `permissions: {}` and moving
     the inherited scopes down to each job that does not already set its own `permissions:`.
  5. With -ZizmorFix (or -ZizmorFixMode safe|unsafe-only|all), runs `zizmor --fix=<mode>`
     before locking (default mode: `safe`; specifying `-ZizmorFixMode` enables fixing).
  6. Runs `gh actions-lock --no-interactive` (narrowing major refs like @v7 to full
     semver tags like @v7.0.1 unless -NoNarrow or -UnpinToMajor is set, and writing
     .github/workflows/actions.lock), then verifies with `gh actions-lock --verify --no-interactive`.
  7. With -RunZizmor, audits remaining findings (e.g. reusable workflows or composite
     actions that actions.lock does not yet cover).

Does not clone, commit, push, or create pull requests.

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -WhatIf

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -UnpinToMajor -AddMissingPermissions -FixExcessivePermissions -RunZizmor

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -UnpinToMajor -AddMissingPermissions -FixExcessivePermissions -ZizmorFixMode all -RunZizmor

.EXAMPLE
.\Update-ActionsLockfiles.ps1 -Root C:\repos -RepoFilter '^my-prefix-' -UnpinToMajor -AddMissingPermissions -FixExcessivePermissions -ZizmorFixMode all -RunZizmor

.NOTES
Prerequisites:
  - PowerShell 7.0+ (enforced via #requires -Version 7.0)
      winget install --id Microsoft.PowerShell -e
  - Git (`git`)
      winget install --id Git.Git -e
  - GitHub CLI (`gh`), authenticated with `gh auth login`
      winget install --id GitHub.cli -e
  - GitHub CLI extension `gh actions-lock`
      gh extension install github/gh-actions-lock
      (upgrade: gh extension upgrade gh-actions-lock)
  - zizmor (optional; required only for -RunZizmor, -ZizmorFix, or -ZizmorFixMode)
      winget install --id zizmor.zizmor -e
      (alternatives: brew install zizmor | uv tool install zizmor | pipx install zizmor | cargo install zizmor)
#>
#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]] $Root = @('.'),

    [string[]] $Prefix = @(),

    [string] $RepoFilter,

    [string[]] $Exclude = @(),

    [switch] $SkipMajorBump,

    [switch] $UnpinToMajor,

    [switch] $AddMissingPermissions,

    [switch] $FixExcessivePermissions,

    [switch] $NoNarrow,

    [switch] $RunZizmor,

    [switch] $ZizmorFix,

    [ValidateSet('safe', 'unsafe-only', 'all')]
    [string] $ZizmorFixMode = 'safe'
)

$ErrorActionPreference = 'Stop'
$script:EnableZizmorFix = $ZizmorFix.IsPresent -or $PSBoundParameters.ContainsKey('ZizmorFixMode')

# Matches workflow `uses:` lines referencing a semver tag like @v6, @v7.0.1, or @7.0.1.
$script:UsesTagRegex = [regex]::new(
    '(?m)^(?<prefix>[ \t]*(?:-[ \t]*)?uses:[ \t]*(?<quote>[''"]?))(?<action>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]+)?)@(?<ref>(?:v(?<major>\d+)(?:\.\d+){0,2}|(?<major>\d+)\.\d+(?:\.\d+)?))(?<suffix>\k<quote>(?:[ \t]+#[^\r\n]*)?)(?=\r?$)'
)

# Matches workflow `uses:` lines pinned to a 40-char commit SHA with a semver tag comment like `# v4.0.1` or `# v4`.
$script:UsesShaCommentRegex = [regex]::new(
    '(?m)^(?<prefix>[ \t]*(?:-[ \t]*)?uses:[ \t]*(?<quote>[''"]?))(?<action>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]+)?)@(?<sha>[0-9a-fA-F]{40})\k<quote>[ \t]+#[ \t]*(?<commentTag>v?(?<major>\d+)(?:\.\d+){0,2})(?<rest>[ \t]+[^\r\n]*)?(?=\r?$)'
)

$script:LatestMajorCache = @{}
$script:RepoTagsCache = @{}
$script:MissingTagCache = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$script:MaintainedMajorCache = @{}
$script:ReusableWorkflowCache = @{}

function Assert-Prerequisites {
    $missing = [System.Collections.Generic.List[string]]::new()

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        $missing.Add('git — install with: winget install --id Git.Git -e')
    }

    $hasGh = [bool](Get-Command gh -ErrorAction SilentlyContinue)
    if (-not $hasGh) {
        $missing.Add('gh (GitHub CLI) — install with: winget install --id GitHub.cli -e (then run: gh auth login)')
        $missing.Add('gh actions-lock extension — install with: gh extension install github/gh-actions-lock')
    }
    else {
        $extensions = gh extension list 2>$null
        if ($LASTEXITCODE -ne 0 -or -not ($extensions -match '\bactions-lock\b')) {
            $missing.Add('gh actions-lock extension — install with: gh extension install github/gh-actions-lock')
        }
    }

    if (($RunZizmor -or $script:EnableZizmorFix) -and -not (Get-Command zizmor -ErrorAction SilentlyContinue)) {
        $missing.Add('zizmor — install with: winget install --id zizmor.zizmor -e (or brew/uv/pipx/cargo install zizmor)')
    }

    if ($missing.Count -gt 0) {
        $details = ($missing | ForEach-Object { "  - $_" }) -join [Environment]::NewLine
        throw "Missing required prerequisite(s):$([Environment]::NewLine)$details"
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

function Get-ActionReferenceFiles {
    param([Parameter(Mandatory)][string] $RepoPath)

    $files = [System.Collections.Generic.List[IO.FileInfo]]::new()

    $workflowDir = Join-Path $RepoPath '.github\workflows'
    if (Test-Path -LiteralPath $workflowDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $workflowDir -File | Where-Object { $_.Extension -in @('.yml', '.yaml') })) {
            $files.Add($f)
        }
    }

    $actionsDir = Join-Path $RepoPath '.github\actions'
    if (Test-Path -LiteralPath $actionsDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $actionsDir -Recurse -File | Where-Object { $_.Name -in @('action.yml', 'action.yaml') })) {
            $files.Add($f)
        }
    }

    return $files.ToArray()
}

function Update-WorkflowMajorVersions {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode
    )

    $files = Get-ActionReferenceFiles -RepoPath $RepoPath
    $bumps = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $relPath = $file.FullName.Substring($RepoPath.Length).TrimStart('\', '/').Replace('\', '/')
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
                File   = $relPath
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

function Get-RepoTagMap {
    param([Parameter(Mandatory)][string] $RepoSlug)

    $key = $RepoSlug.ToLowerInvariant()
    if ($script:RepoTagsCache.ContainsKey($key)) {
        return $script:RepoTagsCache[$key]
    }

    $map = @{}
    $lines = gh api "repos/$RepoSlug/tags?per_page=100" --jq '.[] | "\(.name) \(.commit.sha)"' 2>$null
    if ($LASTEXITCODE -eq 0 -and $lines) {
        foreach ($line in @($lines)) {
            $parts = $line -split ' ', 2
            if ($parts.Count -eq 2 -and $parts[0] -and $parts[1]) {
                $map[$parts[0]] = $parts[1]
            }
        }
    }

    $script:RepoTagsCache[$key] = $map
    return $map
}

function Get-ActionTagCommitSha {
    param(
        [Parameter(Mandatory)][string] $RepoSlug,
        [Parameter(Mandatory)][string] $TagName
    )

    $tagMap = Get-RepoTagMap -RepoSlug $RepoSlug
    if ($tagMap.ContainsKey($TagName)) {
        return $tagMap[$TagName]
    }

    $missKey = "$($RepoSlug.ToLowerInvariant())@$TagName"
    if ($script:MissingTagCache.Contains($missKey)) {
        return $null
    }

    # Fallback for repos with >100 tags where a floating major tag may not be in the first page.
    $ref = gh api "repos/$RepoSlug/git/ref/tags/$TagName" --jq 'if type == "object" then .ref else empty end' 2>$null
    if ($LASTEXITCODE -eq 0 -and $ref -eq "refs/tags/$TagName") {
        $sha = gh api "repos/$RepoSlug/commits/$TagName" --jq '.sha' 2>$null
        if ($LASTEXITCODE -eq 0 -and $sha -match '^[0-9a-fA-F]{40}$') {
            $tagMap[$TagName] = $sha
            return $sha
        }
    }

    [void]$script:MissingTagCache.Add($missKey)
    return $null
}

function Resolve-MaintainedMajorTag {
    param(
        [Parameter(Mandatory)][string] $RepoSlug,
        [Parameter(Mandatory)][int] $Major
    )

    # Never collapse v0.x.y releases into a floating v0 tag.
    if ($Major -le 0) { return $null }

    $cacheKey = "$($RepoSlug.ToLowerInvariant())@$Major"
    if ($script:MaintainedMajorCache.ContainsKey($cacheKey)) {
        return $script:MaintainedMajorCache[$cacheKey]
    }

    $tagMap = Get-RepoTagMap -RepoSlug $RepoSlug
    $latestVer = $null
    $latestSha = $null
    foreach ($tagName in $tagMap.Keys) {
        if ($tagName -match "^v?$Major\.(\d+)(?:\.(\d+))?$") {
            $minor = [int]$Matches[1]
            $patch = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
            $ver = [version]::new($Major, $minor, $patch)
            if ($null -eq $latestVer -or $ver -gt $latestVer) {
                $latestVer = $ver
                $latestSha = $tagMap[$tagName]
            }
        }
    }

    $resolved = $null
    foreach ($candidate in @("v$Major", "$Major")) {
        $majorSha = Get-ActionTagCommitSha -RepoSlug $RepoSlug -TagName $candidate
        if (-not $majorSha) { continue }
        # Only treat the major tag as maintained if it points to the latest semver tag in that major (when semver tags exist).
        if ($null -eq $latestSha -or $majorSha.Equals($latestSha, [StringComparison]::OrdinalIgnoreCase)) {
            $resolved = $candidate
            break
        }
    }

    $script:MaintainedMajorCache[$cacheKey] = $resolved
    return $resolved
}

function Update-WorkflowToMajorRefs {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode,
        [switch] $AllowMajorBump,
        [System.Collections.Generic.HashSet[string]] $AlreadyBumped
    )

    $files = Get-ActionReferenceFiles -RepoPath $RepoPath
    $unpinned = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $relPath = $file.FullName.Substring($RepoPath.Length).TrimStart('\', '/').Replace('\', '/')
        $content = [IO.File]::ReadAllText($file.FullName)

        # 1. Unpin specific semver tags (e.g. @v7.0.1 or @7.0.1 -> @v7) when a maintained major tag exists.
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
            if ($AlreadyBumped -and $AlreadyBumped.Contains("$relPath|$action|$currentRef")) {
                return $m.Value
            }

            $segments = $action.Split('/')
            $repoSlug = "$($segments[0])/$($segments[1])"
            $major = [int]$m.Groups['major'].Value

            $targetRef = Resolve-MaintainedMajorTag -RepoSlug $repoSlug -Major $major
            if ($null -eq $targetRef) {
                Write-Warning "${relPath}: keeping $action@$currentRef (no maintained floating major tag v$major found upstream)."
                return $m.Value
            }

            $unpinned.Add([pscustomobject]@{
                File   = $relPath
                Action = $action
                From   = $currentRef
                To     = $targetRef
            })
            return "$($m.Groups['prefix'].Value)$action@$targetRef$($m.Groups['suffix'].Value)"
        })

        # 2. Unpin inline 40-char SHA refs with semver tag comments (e.g. @<sha> # v4.0.1 -> @v4 or verified @v4.0.1).
        $updated = $script:UsesShaCommentRegex.Replace($updated, {
            param($m)
            $action = $m.Groups['action'].Value
            if ($action -match '/\.github/workflows/') {
                return $m.Value
            }

            $segments = $action.Split('/')
            $repoSlug = "$($segments[0])/$($segments[1])"
            $sha = $m.Groups['sha'].Value
            $commentTag = $m.Groups['commentTag'].Value
            $commentMajor = [int]$m.Groups['major'].Value

            $targetMajor = $commentMajor
            if ($AllowMajorBump) {
                $latestMajor = Get-LatestStableMajorVersion -RepoSlug $repoSlug
                if ($null -ne $latestMajor -and $latestMajor -gt $targetMajor) {
                    $targetMajor = $latestMajor
                }
            }

            $targetRef = Resolve-MaintainedMajorTag -RepoSlug $repoSlug -Major $targetMajor

            # Fallback: if no maintained floating major tag exists, switch to the exact tag from the comment
            # ONLY when that tag points to the exact same commit SHA.
            if ($null -eq $targetRef) {
                $exactCandidates = @($commentTag, "v$($commentTag.TrimStart('v'))") | Select-Object -Unique
                foreach ($exact in $exactCandidates) {
                    $exactSha = Get-ActionTagCommitSha -RepoSlug $repoSlug -TagName $exact
                    if ($exactSha -and $exactSha.Equals($sha, [StringComparison]::OrdinalIgnoreCase)) {
                        $targetRef = $exact
                        break
                    }
                }
            }

            if ($null -eq $targetRef) {
                Write-Warning "${relPath}: keeping inline SHA for $action@$sha (# $commentTag does not resolve to a maintained major tag or matching release tag)."
                return $m.Value
            }

            $unpinned.Add([pscustomobject]@{
                File   = $relPath
                Action = $action
                From   = "$sha ($commentTag)"
                To     = $targetRef
            })

            $quote = $m.Groups['quote'].Value
            $rest = $m.Groups['rest'].Value.Trim()
            $trailingComment = if ($rest) { " # $rest" } else { '' }
            return "$($m.Groups['prefix'].Value)$action@$targetRef$quote$trailingComment"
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

function Format-PermissionsYamlLines {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary] $Scopes,
        [string] $Indent = ''
    )

    if ($Scopes.Count -eq 0) {
        return @("${Indent}permissions: {}")
    }

    $result = [System.Collections.Generic.List[string]]::new()
    $result.Add("${Indent}permissions:")
    foreach ($k in $Scopes.Keys) {
        $result.Add("${Indent}  ${k}: $($Scopes[$k])")
    }
    return $result.ToArray()
}

function Get-WorkflowJobBlocks {
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines)

    $jobsLineIdx = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^jobs\s*:(?:\s*#.*)?$') {
            $jobsLineIdx = $i
            break
        }
    }
    if ($jobsLineIdx -lt 0) { return @() }

    $jobsEndIdx = $Lines.Count - 1
    for ($i = $jobsLineIdx + 1; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^[A-Za-z0-9_-]+\s*:') {
            $jobsEndIdx = $i - 1
            break
        }
    }

    $jobIndent = $null
    for ($i = $jobsLineIdx + 1; $i -le $jobsEndIdx; $i++) {
        $l = $Lines[$i]
        if ($l -match '^\s*$' -or $l -match '^\s*#') { continue }
        $indent = ([regex]::Match($l, '^[ \t]*')).Length
        if ($indent -gt 0 -and ($null -eq $jobIndent -or $indent -lt $jobIndent)) {
            $jobIndent = $indent
        }
    }
    if ($null -eq $jobIndent) { return @() }

    $headers = [System.Collections.Generic.List[pscustomobject]]::new()
    for ($i = $jobsLineIdx + 1; $i -le $jobsEndIdx; $i++) {
        $l = $Lines[$i]
        if ($l -match '^\s*$' -or $l -match '^\s*#') { continue }
        $indent = ([regex]::Match($l, '^[ \t]*')).Length
        if ($indent -eq $jobIndent -and $l -match '^[ \t]+(?<name>[A-Za-z0-9_.-]+)\s*:') {
            $headers.Add([pscustomobject]@{
                Name       = $Matches['name']
                HeaderLine = $i
                IndentStr  = $l.Substring(0, $indent)
            })
        }
    }

    $blocks = [System.Collections.Generic.List[pscustomobject]]::new()
    for ($h = 0; $h -lt $headers.Count; $h++) {
        $start = $headers[$h].HeaderLine
        $end = if ($h + 1 -lt $headers.Count) { $headers[$h + 1].HeaderLine - 1 } else { $jobsEndIdx }

        $bodyIndentStr = $null
        $hasPerms = $false
        for ($i = $start + 1; $i -le $end; $i++) {
            $l = $Lines[$i]
            if ($l -match '^\s*$' -or $l -match '^\s*#') { continue }
            $indent = ([regex]::Match($l, '^[ \t]*')).Length
            if ($indent -gt $jobIndent) {
                if ($null -eq $bodyIndentStr) {
                    $bodyIndentStr = $l.Substring(0, $indent)
                }
                if ($indent -le ($jobIndent + 4) -and $l -match '^[ \t]+permissions\s*:') {
                    $hasPerms = $true
                }
            }
        }
        if ($null -eq $bodyIndentStr) {
            $bodyIndentStr = $headers[$h].IndentStr + '  '
        }

        $blocks.Add([pscustomobject]@{
            Name           = $headers[$h].Name
            HeaderLine     = $start
            EndLine        = $end
            BodyIndent     = $bodyIndentStr
            HasPermissions = $hasPerms
            Content        = ($Lines[$start..$end] -join "`n")
        })
    }

    return $blocks.ToArray()
}

function Get-TopLevelPermissionsBlock {
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines)

    $validScopes = 'actions|artifact-metadata|attestations|checks|contents|deployments|discussions|id-token|issues|models|packages|pages|pull-requests|repository-projects|security-events|statuses'

    $startIdx = -1
    $val = ''
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^permissions\s*:\s*(?<val>.*)$') {
            $startIdx = $i
            $val = ($Matches['val'] -replace '\s+#.*$', '').Trim()
            break
        }
    }
    if ($startIdx -lt 0) { return $null }

    $scopes = [ordered]@{}
    $special = $null
    $endIdx = $startIdx

    if ($val -eq '{}') {
        # Empty permissions map
    }
    elseif ($val -in @('read-all', 'write-all')) {
        $special = $val
    }
    elseif ($val -match '^\{(?<inner>[^}]*)\}$') {
        foreach ($pair in ($Matches['inner'] -split ',')) {
            if ($pair -match "^\s*(?<scope>$validScopes)\s*:\s*(?<level>read|write|none)\s*$") {
                $scopes[$Matches['scope'].ToLowerInvariant()] = $Matches['level'].ToLowerInvariant()
            }
        }
    }
    elseif ($val -eq '') {
        $j = $startIdx + 1
        while ($j -lt $Lines.Count) {
            $sub = $Lines[$j]
            if ($sub -match '^\s*$') {
                $j++
                continue
            }
            if ($sub -notmatch '^[ \t]+') { break }
            $cleanSub = ($sub -replace '\s+#.*$', '').Trim()
            if ($cleanSub -match "^(?<scope>$validScopes)\s*:\s*(?<level>read|write|none)$") {
                $scopes[$Matches['scope'].ToLowerInvariant()] = $Matches['level'].ToLowerInvariant()
                $endIdx = $j
            }
            elseif ($sub -match '^[ \t]+#') {
                $endIdx = $j
            }
            $j++
        }
    }

    return [pscustomobject]@{
        StartLine = $startIdx
        EndLine   = $endIdx
        Scopes    = $scopes
        Special   = $special
        HasWrite  = ($special -eq 'write-all' -or ($scopes.Values -contains 'write'))
    }
}

function Get-WorkflowJobPermissionsInfo {
    param([Parameter(Mandatory)][string] $Content)

    $lines = $Content -split '\r?\n'
    $blocks = @(Get-WorkflowJobBlocks -Lines $lines)
    return [pscustomobject]@{
        JobCount               = $blocks.Count
        AllJobsHavePermissions = ($blocks.Count -gt 0 -and -not ($blocks.HasPermissions -contains $false))
    }
}

function Merge-WorkflowPermissions {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Specialized.OrderedDictionary] $Target,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary] $Source
    )

    $rank = @{ 'none' = 0; 'read' = 1; 'write' = 2 }
    foreach ($key in $Source.Keys) {
        $incoming = ([string]$Source[$key]).ToLowerInvariant()
        if (-not $rank.ContainsKey($incoming) -or $incoming -eq 'none') { continue }

        if (-not $Target.Contains($key)) {
            $Target[$key] = $incoming
        }
        else {
            $existing = ([string]$Target[$key]).ToLowerInvariant()
            if ($rank[$incoming] -gt ($rank[$existing] ?? 0)) {
                $Target[$key] = $incoming
            }
        }
    }
}

function Get-InferredPermissionsFromActions {
    param([Parameter(Mandatory)][string] $Content)

    $perms = [ordered]@{}
    if ($Content -match '(?i)uses:\s*[''"]?actions/checkout@') {
        $perms['contents'] = 'read'
    }
    if ($Content -match '(?i)uses:\s*[''"]?(azure/login|aws-actions/configure-aws-credentials|google-github-actions/auth)@' -or
        $Content -match '(?im)^\s*ARM_USE_OIDC\s*:\s*[''"]?true\b') {
        $perms['id-token'] = 'write'
    }
    if ($Content -match '(?i)uses:\s*[''"]?github/codeql-action/(analyze|upload-sarif)@') {
        if (-not $perms.Contains('contents')) { $perms['contents'] = 'read' }
        $perms['actions'] = 'read'
        $perms['security-events'] = 'write'
    }
    if ($Content -match '(?i)uses:\s*[''"]?actions/attest-build-provenance@') {
        $perms['id-token'] = 'write'
        $perms['attestations'] = 'write'
    }
    if ($Content -match '(?i)uses:\s*[''"]?peter-evans/create-pull-request@') {
        $perms['contents'] = 'write'
        $perms['pull-requests'] = 'write'
    }
    if ($Content -match '(?i)uses:\s*[''"]?actions/deploy-pages@') {
        $perms['pages'] = 'write'
        $perms['id-token'] = 'write'
    }

    return $perms
}

function Get-DeclaredPermissionsFromYaml {
    param([Parameter(Mandatory)][string] $Content)

    $validScopes = 'actions|artifact-metadata|attestations|checks|contents|deployments|discussions|id-token|issues|models|packages|pages|pull-requests|repository-projects|security-events|statuses'
    $scopes = [ordered]@{}
    $hasDeclared = $false
    $special = $null

    $lines = $Content -split '\r?\n'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        # Match top-level (indent 0) or job-level (typically 4 spaces) `permissions:` keys.
        if ($line -notmatch '^(?<indent>[ \t]{0,6})permissions\s*:\s*(?<val>.*)$') { continue }

        $permIndent = $Matches['indent'].Length
        $val = ($Matches['val'] -replace '\s+#.*$', '').Trim()

        if ($val -eq '{}') {
            $hasDeclared = $true
            continue
        }
        if ($val -in @('read-all', 'write-all')) {
            $hasDeclared = $true
            if ($val -eq 'write-all' -or $null -eq $special) { $special = $val }
            continue
        }
        if ($val -match '^\{(?<inner>[^}]*)\}$') {
            $hasDeclared = $true
            foreach ($pair in ($Matches['inner'] -split ',')) {
                if ($pair -match "^\s*(?<scope>$validScopes)\s*:\s*(?<level>read|write|none)\s*$") {
                    Merge-WorkflowPermissions -Target $scopes -Source @{ $Matches['scope'].ToLowerInvariant() = $Matches['level'].ToLowerInvariant() }
                }
            }
            continue
        }
        if ($val -ne '') { continue }

        # Block mapping: consume subsequent indented scope entries.
        $foundEntries = $false
        $j = $i + 1
        while ($j -lt $lines.Count) {
            $sub = $lines[$j]
            if ($sub -match '^\s*$' -or $sub -match '^\s*#') {
                $j++
                continue
            }
            $subIndent = ([regex]::Match($sub, '^[ \t]*')).Length
            if ($subIndent -le $permIndent) { break }

            $cleanSub = ($sub -replace '\s+#.*$', '').Trim()
            if ($cleanSub -match "^(?<scope>$validScopes)\s*:\s*(?<level>read|write|none)$") {
                $foundEntries = $true
                Merge-WorkflowPermissions -Target $scopes -Source @{ $Matches['scope'].ToLowerInvariant() = $Matches['level'].ToLowerInvariant() }
            }
            $j++
        }

        if ($foundEntries) {
            $hasDeclared = $true
            $i = $j - 1
        }
    }

    return [pscustomobject]@{
        HasDeclared = $hasDeclared
        Scopes      = $scopes
        Special     = $special
    }
}

function Get-RemoteWorkflowContent {
    param(
        [Parameter(Mandatory)][string] $RepoSlug,
        [Parameter(Mandatory)][string] $WorkflowPath,
        [Parameter(Mandatory)][string] $Ref
    )

    $cacheKey = "$($RepoSlug.ToLowerInvariant())/$WorkflowPath@$Ref"
    if ($script:ReusableWorkflowCache.ContainsKey($cacheKey)) {
        return $script:ReusableWorkflowCache[$cacheKey]
    }

    $escapedRef = [uri]::EscapeDataString($Ref)
    $rawLines = gh api "repos/$RepoSlug/contents/${WorkflowPath}?ref=$escapedRef" -H 'Accept: application/vnd.github.raw+json' 2>$null
    $content = if ($LASTEXITCODE -eq 0 -and $null -ne $rawLines) {
        (@($rawLines) -join "`n")
    }
    else {
        $null
    }

    $script:ReusableWorkflowCache[$cacheKey] = $content
    return $content
}

function Resolve-ReusableWorkflowPermissions {
    param(
        [Parameter(Mandatory)][string] $Content,
        [string] $LocalRepoPath,
        [string] $RemoteRepoSlug,
        [string] $RemoteRef,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Specialized.OrderedDictionary] $TargetPerms,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]] $ReviewReasons,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]] $Visited,
        [int] $Depth = 0
    )

    if ($Depth -ge 4) { return }

    $calls = [System.Collections.Generic.List[pscustomobject]]::new()

    # Remote reusable workflow calls: uses: owner/repo/.github/workflows/file.yaml@ref
    foreach ($m in [regex]::Matches($Content, '(?m)^[ \t]*uses:[ \t]*[''"]?(?<slug>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/(?<path>\.github/workflows/[^\s@''"#]+\.ya?ml)@(?<ref>[^\s''"#]+)[''"]?')) {
        $calls.Add([pscustomobject]@{
            Kind = 'Remote'
            Slug = $m.Groups['slug'].Value
            Path = $m.Groups['path'].Value
            Ref  = $m.Groups['ref'].Value
        })
    }

    # Local/self reusable workflow calls: uses: ./.github/workflows/file.yaml or $/.github/workflows/file.yaml
    foreach ($m in [regex]::Matches($Content, '(?m)^[ \t]*uses:[ \t]*[''"]?(?:\.|\$)/(?<path>\.github/workflows/[^\s@''"#]+\.ya?ml)[''"]?')) {
        $calls.Add([pscustomobject]@{
            Kind = 'Local'
            Slug = $RemoteRepoSlug
            Path = $m.Groups['path'].Value
            Ref  = $RemoteRef
        })
    }

    foreach ($call in $calls) {
        $childContent = $null
        $childLocalPath = $null
        $childRemoteSlug = $null
        $childRemoteRef = $null

        if ($call.Kind -eq 'Remote') {
            $displayRef = "$($call.Slug)/$($call.Path)@$($call.Ref)"
            $visitKey = "remote:$($displayRef.ToLowerInvariant())"
            if (-not $Visited.Add($visitKey)) { continue }

            $childContent = Get-RemoteWorkflowContent -RepoSlug $call.Slug -WorkflowPath $call.Path -Ref $call.Ref
            $childRemoteSlug = $call.Slug
            $childRemoteRef = $call.Ref
        }
        elseif ($RemoteRepoSlug -and $RemoteRef) {
            # Local call inside a remote reusable workflow resolves in that remote repo at the same ref.
            $displayRef = "$RemoteRepoSlug/$($call.Path)@$RemoteRef"
            $visitKey = "remote:$($displayRef.ToLowerInvariant())"
            if (-not $Visited.Add($visitKey)) { continue }

            $childContent = Get-RemoteWorkflowContent -RepoSlug $RemoteRepoSlug -WorkflowPath $call.Path -Ref $RemoteRef
            $childRemoteSlug = $RemoteRepoSlug
            $childRemoteRef = $RemoteRef
        }
        elseif ($LocalRepoPath) {
            $displayRef = "./$($call.Path)"
            $fullPath = Join-Path $LocalRepoPath ($call.Path -replace '/', [IO.Path]::DirectorySeparatorChar)
            $visitKey = "local:$($fullPath.ToLowerInvariant())"
            if (-not $Visited.Add($visitKey)) { continue }

            if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
                $childContent = [IO.File]::ReadAllText($fullPath)
            }
            $childLocalPath = $LocalRepoPath
        }
        else {
            continue
        }

        if ($null -eq $childContent) {
            $ReviewReasons.Add("could not inspect reusable workflow $displayRef")
            continue
        }

        $declared = Get-DeclaredPermissionsFromYaml -Content $childContent
        if ($declared.Special) {
            $ReviewReasons.Add("reusable workflow $displayRef uses $($declared.Special)")
        }
        Merge-WorkflowPermissions -Target $TargetPerms -Source $declared.Scopes

        # Follow nested reusable workflow calls before deciding whether to fall back to action inference.
        $countBefore = $TargetPerms.Count
        Resolve-ReusableWorkflowPermissions `
            -Content $childContent `
            -LocalRepoPath $childLocalPath `
            -RemoteRepoSlug $childRemoteSlug `
            -RemoteRef $childRemoteRef `
            -TargetPerms $TargetPerms `
            -ReviewReasons $ReviewReasons `
            -Visited $Visited `
            -Depth ($Depth + 1)

        if (-not $declared.HasDeclared) {
            $inferredChild = Get-InferredPermissionsFromActions -Content $childContent
            Merge-WorkflowPermissions -Target $TargetPerms -Source $inferredChild
            if ($TargetPerms.Count -eq $countBefore -or $inferredChild.Count -gt 0) {
                $ReviewReasons.Add("reusable workflow $displayRef has no explicit permissions (inferred from actions)")
            }
        }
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

        $eol = if ($content -match "`r`n") { "`r`n" } else { "`n" }
        $lines = $content -split '\r?\n'
        $jobBlocks = @(Get-WorkflowJobBlocks -Lines $lines)
        if ($jobBlocks.Count -eq 0 -or -not ($jobBlocks.HasPermissions -contains $false)) { continue }

        $reviewReasons = [System.Collections.Generic.List[string]]::new()
        $perJobPerms = @{}
        $anyJobWrite = $false
        $anyJobPreScoped = ($jobBlocks.HasPermissions -contains $true)

        foreach ($job in $jobBlocks) {
            if ($job.HasPermissions) { continue }
            $jobPerms = Get-InferredPermissionsFromActions -Content $job.Content
            $visited = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $null = $visited.Add("local:$($file.FullName.ToLowerInvariant())")
            Resolve-ReusableWorkflowPermissions `
                -Content $job.Content `
                -LocalRepoPath $RepoPath `
                -TargetPerms $jobPerms `
                -ReviewReasons $reviewReasons `
                -Visited $visited

            $perJobPerms[$job.HeaderLine] = $jobPerms
            if ($jobPerms.Values -contains 'write') { $anyJobWrite = $true }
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

        $useJobLevel = ($jobBlocks.Count -gt 1 -and ($anyJobWrite -or $anyJobPreScoped))
        $updated = $content
        $summaryPerms = ''

        if ($useJobLevel) {
            $newLines = [System.Collections.Generic.List[string]]::new()
            $insertedTop = $false
            $jobByHeader = @{}
            foreach ($job in $jobBlocks) { $jobByHeader[$job.HeaderLine] = $job }

            for ($i = 0; $i -lt $lines.Count; $i++) {
                if (-not $insertedTop -and $lines[$i] -match '^jobs\s*:(?:\s*#.*)?$') {
                    $newLines.Add('permissions: {}')
                    $newLines.Add('')
                    $insertedTop = $true
                }
                $newLines.Add($lines[$i])
                if ($jobByHeader.ContainsKey($i)) {
                    $job = $jobByHeader[$i]
                    if (-not $job.HasPermissions) {
                        foreach ($pl in (Format-PermissionsYamlLines -Scopes $perJobPerms[$i] -Indent $job.BodyIndent)) {
                            $newLines.Add($pl)
                        }
                    }
                }
            }
            $updated = $newLines -join $eol
            $summaryPerms = 'top:{}, per-job'
        }
        else {
            $perms = [ordered]@{}
            foreach ($job in $jobBlocks) {
                if ($perJobPerms.ContainsKey($job.HeaderLine)) {
                    Merge-WorkflowPermissions -Target $perms -Source $perJobPerms[$job.HeaderLine]
                }
            }
            $permBlock = ((Format-PermissionsYamlLines -Scopes $perms) -join $eol) + "$eol$eol"
            $updated = [regex]::Replace($content, '(?m)^jobs\s*:', {
                param($m)
                return $permBlock + $m.Value
            }, 1)
            $summaryPerms = if ($perms.Count -eq 0) { '{}' } else { ($perms.Keys | ForEach-Object { "${_}:$($perms[$_])" }) -join ', ' }
        }

        if ($updated -ne $content -and -not $WhatIfMode) {
            [IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
        }

        $uniqueReasons = @($reviewReasons | Select-Object -Unique)
        if ($uniqueReasons.Count -gt 0) {
            Write-Warning "$($file.Name): added inferred permissions; review recommended ($($uniqueReasons -join '; '))."
        }

        $changes.Add([pscustomobject]@{
            File          = $file.Name
            Permissions   = $summaryPerms
            ReviewReasons = $uniqueReasons
        })
    }

    return $changes.ToArray()
}

function Repair-ExcessiveWorkflowPermissions {
    param(
        [Parameter(Mandatory)][string] $RepoPath,
        [switch] $WhatIfMode
    )

    $workflowDir = Join-Path $RepoPath '.github\workflows'
    $files = Get-ChildItem -LiteralPath $workflowDir -File |
        Where-Object { $_.Extension -in @('.yml', '.yaml') }

    $fixes = [System.Collections.Generic.List[pscustomobject]]::new()

    foreach ($file in $files) {
        $content = [IO.File]::ReadAllText($file.FullName)
        $eol = if ($content -match "`r`n") { "`r`n" } else { "`n" }
        $lines = $content -split '\r?\n'

        $top = Get-TopLevelPermissionsBlock -Lines $lines
        if ($null -eq $top -or -not $top.HasWrite) { continue }

        if ($top.Special -eq 'write-all') {
            Write-Warning "$($file.Name): top-level 'permissions: write-all' cannot be narrowed safely without review; skipping."
            continue
        }

        $jobBlocks = @(Get-WorkflowJobBlocks -Lines $lines)
        if ($jobBlocks.Count -le 1) { continue }

        $jobByHeader = @{}
        foreach ($job in $jobBlocks) { $jobByHeader[$job.HeaderLine] = $job }

        $newLines = [System.Collections.Generic.List[string]]::new()
        $jobsUpdated = 0

        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($i -eq $top.StartLine) {
                $newLines.Add('permissions: {}')
                $i = $top.EndLine
                continue
            }

            $newLines.Add($lines[$i])
            if ($jobByHeader.ContainsKey($i)) {
                $job = $jobByHeader[$i]
                if (-not $job.HasPermissions) {
                    foreach ($pl in (Format-PermissionsYamlLines -Scopes $top.Scopes -Indent $job.BodyIndent)) {
                        $newLines.Add($pl)
                    }
                    $jobsUpdated++
                }
            }
        }

        $updated = $newLines -join $eol
        if ($updated -ne $content) {
            if (-not $WhatIfMode) {
                [IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
            }
            $fixes.Add([pscustomobject]@{
                File        = $file.Name
                JobsUpdated = $jobsUpdated
                Scopes      = ($top.Scopes.Keys | ForEach-Object { "${_}:$($top.Scopes[$_])" }) -join ', '
            })
        }
    }

    return $fixes.ToArray()
}

function Get-LocalRepositories {
    $activePrefixes = @($Prefix | Where-Object { $_ -ne '' })
    $prefixPattern = if ($activePrefixes.Count -gt 0) {
        '^(' + (($activePrefixes | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    } else { $null }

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
                if ($prefixPattern -and $repoDir.Name -notmatch $prefixPattern) { continue }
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
            PermissionsFixed  = 0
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
        $unpinned = @(Update-WorkflowToMajorRefs -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode -AllowMajorBump:(-not $SkipMajorBump) -AlreadyBumped:$bumpedSet)
    }

    $permChanges = @()
    if ($AddMissingPermissions) {
        $permChanges = @(Add-MissingWorkflowPermissions -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode)
    }
    $permReviewFiles = @($permChanges | Where-Object { $_.ReviewReasons.Count -gt 0 } | ForEach-Object { $_.File })

    $permFixes = @()
    if ($FixExcessivePermissions) {
        $permFixes = @(Repair-ExcessiveWorkflowPermissions -RepoPath $RepoDir.FullName -WhatIfMode:$whatIfMode)
    }

    $zizmorFindings = $null
    $lockValid = $null

    Push-Location -LiteralPath $RepoDir.FullName
    try {
        if ($script:EnableZizmorFix -and -not $whatIfMode -and $PSCmdlet.ShouldProcess($RepoDir.Name, "Run zizmor --fix=$ZizmorFixMode")) {
            zizmor "--fix=$ZizmorFixMode" '--collect=workflows,actions' . 2>&1 | Out-Null
        }

        if ($whatIfMode) {
            $lockJson = gh actions-lock --no-fix --no-interactive '--json=valid,findings' 2>$null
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
            $zOut = zizmor --format=json '--collect=workflows,actions' . 2>$null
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
            PermissionsFixed  = $permFixes.Count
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
            PermissionsFixed  = $null
            PermissionsReview = $null
            LockfileValid     = $null
            ZizmorFindings    = $null
            Error             = $_.Exception.Message
        }
    }
}
