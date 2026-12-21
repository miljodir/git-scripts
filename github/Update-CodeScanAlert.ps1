<#
.SYNOPSIS
    Bulk-preview or dismiss GitHub Code Scanning alerts across an organization or selected repositories.

.DESCRIPTION
    Queries open GitHub Code Scanning alerts using the GitHub CLI (`gh`) with server-side
    filtering (`per_page=100`, optional `tool_name`, and direct per-repository endpoints when
    `-Repository` is supplied), narrows results by repository, rule ID, and/or file path,
    and dismisses matched alerts in parallel.

    GitHub's Code Scanning API only supports transitioning alerts to `dismissed` (not `fixed`).
    Always requires at least one `-RuleId` or `-PathLike` selector so unrelated alerts cannot
    be dismissed accidentally. Supports `-WhatIf` for safe dry-run previews.

.PARAMETER Org
    GitHub organization name. Defaults to 'miljodir'.

.PARAMETER Repository
    Optional list of specific repository names to query directly via
    `/repos/{org}/{repo}/code-scanning/alerts` instead of paginating the entire organization.

.PARAMETER RepoPrefix
    Optional list of repository name prefixes (case-insensitive) to include when querying
    organization-wide alerts (for example `@('app-', 'svc-')`).

.PARAMETER RepoFilter
    Optional regular expression to match repository names (case-insensitive).

.PARAMETER Tool
    Optional code scanning tool name (for example `CodeQL`, `checkov`, `Trivy`).
    Passed as `tool_name` to the GitHub API to reduce payload size.

.PARAMETER RuleId
    One or more rule IDs to match (case-insensitive). At least one of `-RuleId` or `-PathLike`
    is required.

.PARAMETER PathLike
    One or more wildcard patterns (`-like`) matched against the alert's most recent file path
    (for example `'*-values.yaml'` or `'fluxcd/base/*'`). At least one of `-RuleId` or `-PathLike`
    is required.

.PARAMETER DismissReason
    GitHub dismissal reason: `false positive`, `won't fix`, or `used in tests`.
    Defaults to `won't fix`.

.PARAMETER DismissComment
    Audit comment recorded on each dismissed alert.

.PARAMETER ThrottleLimit
    Maximum number of concurrent `PATCH` requests when dismissing alerts (1-32). Defaults to 8.

.EXAMPLE
    .\github\Update-CodeScanAlert.ps1 -Org my-org -RepoPrefix @('app-', 'svc-') -Tool CodeQL `
        -RuleId @('actions/missing-workflow-permissions', 'actions/unpinned-tag') `
        -DismissReason "won't fix" -DismissComment "Fixed in workflows; stale CodeQL analysis no longer runs." -WhatIf

    Previews all matching open CodeQL alerts across `app-*` and `svc-*` repositories without modifying them.

.EXAMPLE
    .\github\Update-CodeScanAlert.ps1 -Org my-org -Repository @('example-repo') -Tool checkov `
        -RuleId @('CKV_K8S_14') -PathLike @('fluxcd/base/*') `
        -DismissReason "false positive" -DismissComment "Image tag is injected by Kustomize overlays."

    Dismisses matching Checkov alerts in a single repository directly.

.NOTES
    Prerequisites:
      - PowerShell 7.0+ (`pwsh`)
      - GitHub CLI (`gh`) authenticated with `security_events` scope (`gh auth login`)
#>

#requires -Version 7.0

[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string] $Org = 'miljodir',

    [Parameter(Mandatory = $false)]
    [string[]] $Repository = @(),

    [Parameter(Mandatory = $false)]
    [string[]] $RepoPrefix = @(),

    [Parameter(Mandatory = $false)]
    [string] $RepoFilter = '',

    [Parameter(Mandatory = $false)]
    [string] $Tool = '',

    [Parameter(Mandatory = $false)]
    [string[]] $RuleId = @(),

    [Parameter(Mandatory = $false)]
    [string[]] $PathLike = @(),

    [Parameter(Mandatory = $false)]
    [ValidateSet('false positive', "won't fix", 'used in tests')]
    [string] $DismissReason = "won't fix",

    [Parameter(Mandatory = $false)]
    [string] $DismissComment = 'Bulk dismissed via Update-CodeScanAlert.ps1',

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 32)]
    [int] $ThrottleLimit = 8
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-CodeScanPrerequisites {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw "Required prerequisite missing: GitHub CLI ('gh'). Install from https://cli.github.com/ and run 'gh auth login'."
    }
}

function Invoke-GhApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]] $Arguments
    )

    $output = & gh api @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
        throw "gh api failed (exit $LASTEXITCODE): $message"
    }

    return ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
}

function ConvertFrom-PaginatedJson {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string] $Json
    )

    if ([string]::IsNullOrWhiteSpace($Json)) {
        return @()
    }

    $parsed = $Json | ConvertFrom-Json
    $items = [System.Collections.Generic.List[object]]::new()

    foreach ($entry in @($parsed)) {
        if ($null -eq $entry) { continue }
        if ($entry -is [System.Collections.IEnumerable] -and $entry -isnot [string] -and $entry -isnot [System.Collections.IDictionary]) {
            foreach ($sub in $entry) {
                if ($null -ne $sub) { [void]$items.Add($sub) }
            }
        } else {
            [void]$items.Add($entry)
        }
    }

    return $items.ToArray()
}

function Get-OpenCodeScanAlerts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Org,

        [Parameter(Mandatory = $false)]
        [string[]] $Repository = @(),

        [Parameter(Mandatory = $false)]
        [string] $Tool = ''
    )

    $queryParams = [System.Collections.Generic.List[string]]::new()
    $queryParams.Add('state=open')
    $queryParams.Add('per_page=100')
    if (-not [string]::IsNullOrWhiteSpace($Tool)) {
        $queryParams.Add("tool_name=$([uri]::EscapeDataString($Tool))")
    }
    $queryString = $queryParams -join '&'

    $normalized = [System.Collections.Generic.List[object]]::new()

    if ($Repository.Count -gt 0) {
        foreach ($repoName in $Repository) {
            if ([string]::IsNullOrWhiteSpace($repoName)) { continue }
            $endpoint = "/repos/$Org/$repoName/code-scanning/alerts?$queryString"
            $rawJson = Invoke-GhApi -Arguments @('--method', 'GET', $endpoint, '--paginate', '--slurp')
            $alerts = ConvertFrom-PaginatedJson -Json $rawJson
            foreach ($alert in $alerts) {
                [void]$normalized.Add([PSCustomObject]@{
                    Repository = $repoName
                    Number     = $alert.number
                    Tool       = $alert.tool.name
                    RuleId     = $alert.rule.id
                    Path       = $alert.most_recent_instance.location.path
                    Url        = $alert.html_url
                })
            }
        }
    } else {
        $endpoint = "/orgs/$Org/code-scanning/alerts?$queryString"
        $rawJson = Invoke-GhApi -Arguments @('--method', 'GET', $endpoint, '--paginate', '--slurp')
        $alerts = ConvertFrom-PaginatedJson -Json $rawJson
        foreach ($alert in $alerts) {
            [void]$normalized.Add([PSCustomObject]@{
                Repository = $alert.repository.name
                Number     = $alert.number
                Tool       = $alert.tool.name
                RuleId     = $alert.rule.id
                Path       = $alert.most_recent_instance.location.path
                Url        = $alert.html_url
            })
        }
    }

    return $normalized.ToArray()
}

function Select-MatchingCodeScanAlerts {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [object[]] $Alerts = @(),

        [string[]] $RepoPrefix = @(),

        [string] $RepoFilter = '',

        [string] $Tool = '',

        [string[]] $RuleId = @(),

        [string[]] $PathLike = @()
    )

    if ($RuleId.Count -eq 0 -and $PathLike.Count -eq 0) {
        throw 'Specify at least one -RuleId or -PathLike filter to avoid accidentally dismissing unrelated alerts.'
    }

    $matched = [System.Collections.Generic.List[object]]::new()

    foreach ($alert in @($Alerts)) {
        if ($null -eq $alert) { continue }

        if ($RepoPrefix.Count -gt 0) {
            $prefixMatch = $false
            foreach ($prefix in $RepoPrefix) {
                if (-not [string]::IsNullOrEmpty($prefix) -and $alert.Repository.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $prefixMatch = $true
                    break
                }
            }
            if (-not $prefixMatch) { continue }
        }

        if (-not [string]::IsNullOrWhiteSpace($RepoFilter) -and ($alert.Repository -notmatch $RepoFilter)) {
            continue
        }

        if (-not [string]::IsNullOrWhiteSpace($Tool) -and -not [string]::Equals($alert.Tool, $Tool, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }

        if ($RuleId.Count -gt 0) {
            $ruleMatch = $false
            foreach ($id in $RuleId) {
                if ([string]::Equals($alert.RuleId, $id, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $ruleMatch = $true
                    break
                }
            }
            if (-not $ruleMatch) { continue }
        }

        if ($PathLike.Count -gt 0) {
            $path = if ($null -ne $alert.Path) { [string]$alert.Path } else { '' }
            $pathMatch = $false
            foreach ($pattern in $PathLike) {
                if ($path -like $pattern) {
                    $pathMatch = $true
                    break
                }
            }
            if (-not $pathMatch) { continue }
        }

        [void]$matched.Add($alert)
    }

    return $matched.ToArray()
}

function Invoke-CodeScanAlertDismissal {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Org,

        [AllowEmptyCollection()]
        [object[]] $Alerts = @(),

        [Parameter(Mandatory = $true)]
        [string] $DismissReason,

        [Parameter(Mandatory = $true)]
        [string] $DismissComment,

        [ValidateRange(1, 32)]
        [int] $ThrottleLimit = 8
    )

    if (@($Alerts).Count -eq 0) {
        return @()
    }

    $results = [System.Collections.Generic.List[object]]::new()

    if ($WhatIfPreference -or $ThrottleLimit -le 1) {
        foreach ($alert in $Alerts) {
            $target = "$Org/$($alert.Repository)#$($alert.Number) ($($alert.Tool) | $($alert.RuleId) | $($alert.Path))"
            if ($PSCmdlet.ShouldProcess($target, "Dismiss alert ($DismissReason)")) {
                try {
                    $endpoint = "/repos/$Org/$($alert.Repository)/code-scanning/alerts/$($alert.Number)"
                    $null = Invoke-GhApi -Arguments @(
                        '--method', 'PATCH',
                        $endpoint,
                        '-f', 'state=dismissed',
                        '-f', "dismissed_reason=$DismissReason",
                        '-f', "dismissed_comment=$DismissComment"
                    )
                    $status = 'Dismissed'
                    $errorMsg = ''
                } catch {
                    $status = 'Failed'
                    $errorMsg = $_.Exception.Message
                }
            } else {
                $status = 'WhatIf'
                $errorMsg = ''
            }

            [void]$results.Add([PSCustomObject]@{
                Repository = $alert.Repository
                Number     = $alert.Number
                Tool       = $alert.Tool
                RuleId     = $alert.RuleId
                Path       = $alert.Path
                Status     = $status
                Error      = $errorMsg
            })
        }

        return $results.ToArray()
    }

    $approved = [System.Collections.Generic.List[object]]::new()
    foreach ($alert in $Alerts) {
        $target = "$Org/$($alert.Repository)#$($alert.Number) ($($alert.Tool) | $($alert.RuleId) | $($alert.Path))"
        if ($PSCmdlet.ShouldProcess($target, "Dismiss alert ($DismissReason)")) {
            [void]$approved.Add($alert)
        } else {
            [void]$results.Add([PSCustomObject]@{
                Repository = $alert.Repository
                Number     = $alert.Number
                Tool       = $alert.Tool
                RuleId     = $alert.RuleId
                Path       = $alert.Path
                Status     = 'Skipped'
                Error      = ''
            })
        }
    }

    if ($approved.Count -gt 0) {
        $parallelResults = $approved | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
            $alert = $_
            $orgName = $using:Org
            $reason = $using:DismissReason
            $comment = $using:DismissComment
            $endpoint = "/repos/$orgName/$($alert.Repository)/code-scanning/alerts/$($alert.Number)"

            $output = & gh api --method PATCH $endpoint -f 'state=dismissed' -f "dismissed_reason=$reason" -f "dismissed_comment=$comment" 2>&1
            if ($LASTEXITCODE -eq 0) {
                $status = 'Dismissed'
                $err = ''
            } else {
                $status = 'Failed'
                $err = ($output | ForEach-Object { $_.ToString() }) -join ' '
            }

            [PSCustomObject]@{
                Repository = $alert.Repository
                Number     = $alert.Number
                Tool       = $alert.Tool
                RuleId     = $alert.RuleId
                Path       = $alert.Path
                Status     = $status
                Error      = $err
            }
        }

        foreach ($item in @($parallelResults)) {
            [void]$results.Add($item)
        }
    }

    return $results.ToArray()
}

if ($MyInvocation.InvocationName -ne '.') {
    Assert-CodeScanPrerequisites

    if ($RuleId.Count -eq 0 -and $PathLike.Count -eq 0) {
        throw 'Specify at least one -RuleId or -PathLike filter to avoid accidentally dismissing unrelated alerts.'
    }

    $openAlerts = Get-OpenCodeScanAlerts -Org $Org -Repository $Repository -Tool $Tool
    $matchedAlerts = Select-MatchingCodeScanAlerts `
        -Alerts $openAlerts `
        -RepoPrefix $RepoPrefix `
        -RepoFilter $RepoFilter `
        -Tool $Tool `
        -RuleId $RuleId `
        -PathLike $PathLike

    Write-Verbose "Fetched $($openAlerts.Count) open alert(s); $($matchedAlerts.Count) matched filters."

    Invoke-CodeScanAlertDismissal `
        -Org $Org `
        -Alerts $matchedAlerts `
        -DismissReason $DismissReason `
        -DismissComment $DismissComment `
        -ThrottleLimit $ThrottleLimit `
        -WhatIf:$WhatIfPreference
}

