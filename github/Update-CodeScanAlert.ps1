#requires -Version 7.0
<#
.SYNOPSIS
Preview scan-infra exceptions. Use -Apply to dismiss matching open alerts.
.EXAMPLE
./Update-CodeScanAlert.ps1 -Tool Checkov
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [ValidateSet('miljodir')]
    [string] $Org = 'miljodir',

    [Parameter(Mandatory)]
    [ValidateSet('Checkov', 'Trivy')]
    [string] $Tool,

    [ValidatePattern('^wl-[\w.-]+$')]
    [string] $Repository,

    [switch] $Apply
)

$ErrorActionPreference = 'Stop'

# Match non-critical scan-infra exceptions.
# Test and production environments enforce Key Vault purge protection,
# private-only networking, and Entra ID-only storage auth (no shared keys)
# via Azure Policy, so those rules are never dismissed in test or production.
$centralizedLogging = @{
    Checkov = @('CKV_AZURE_33', 'CKV_AZURE_206')
    Trivy   = @('AVD-AZU-0040', 'AZU-0040')
}
$devSandboxOnly = @{
    Checkov = @('CKV_AZURE_41', 'CKV_AZURE_114')
    Trivy   = @('AVD-AZU-0017', 'AZU-0017')
}

$endpoint = if ($Repository) {
    "/repos/$Org/$Repository/code-scanning/alerts?tool_name=$Tool&state=open&per_page=100"
}
else {
    "/orgs/$Org/code-scanning/alerts?tool_name=$Tool&state=open&per_page=100"
}

# Finish pagination before dismissals change the set of open alerts.
$json = gh api --paginate --slurp $endpoint
if ($LASTEXITCODE -ne 0) { throw "Could not retrieve $Tool alerts for $Org." }

foreach ($page in (ConvertFrom-Json -InputObject ($json -join "`n") -NoEnumerate)) {
    foreach ($alert in $page) {
        $repo = $alert.repository.full_name
        $path = $alert.most_recent_instance.location.path
        $rule = $alert.rule.id
        if ($alert.tool.name -ne $Tool -or $repo -notmatch '^miljodir/wl-[\w.-]+$') { continue }
        if ($Repository -and $repo -ne "$Org/$Repository") { continue }
        if ($path -cnotmatch '^platform/(dev|test|production)/.+\.tf(\.json)?$' -or $path.Split('/') -contains '..') { continue }
        $environment = $Matches[1]

        if ($environment -in @('dev', 'test') -and $rule -in $centralizedLogging[$Tool]) {
            $reason = 'scan-infra: centralized platform logging/replication policy covers this control in non-production.'
        }
        elseif ($environment -eq 'dev' -and $rule -in $devSandboxOnly[$Tool]) {
            $reason = 'scan-infra: ephemeral dev sandbox exception; strictly enforced in test and production.'
        }
        else { continue }

        $applied = $false
        if ($Apply -and $PSCmdlet.ShouldProcess("$repo alert $($alert.number) ($rule, $path)", 'Dismiss')) {
            gh api --silent --method PATCH "/repos/$repo/code-scanning/alerts/$($alert.number)" `
                -f 'state=dismissed' -f "dismissed_reason=won't fix" -f "dismissed_comment=$reason"
            if ($LASTEXITCODE -ne 0) { throw "Failed to dismiss $($alert.html_url)." }
            $applied = $true
        }
        [pscustomobject]@{
            Repository = $repo
            Rule       = $rule
            Path       = $path
            Url        = $alert.html_url
            Reason     = $reason
            Applied    = $applied
        }
    }
}
