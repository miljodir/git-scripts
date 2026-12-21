#requires -Version 7.0

BeforeAll {
    . "$PSScriptRoot/Update-CodeScanAlert.ps1"
}

Describe 'Update-CodeScanAlert.ps1' {
    It 'flattens slurped paginated JSON arrays' {
        $json = '[[{"number":1},{"number":2}],[{"number":3}]]'
        $items = ConvertFrom-PaginatedJson -Json $json
        $items.Count | Should -Be 3
        ($items | ForEach-Object { $_.number }) | Should -Be @(1, 2, 3)
    }

    It 'queries per-repository endpoints when -Repository is specified and preserves repository name' {
        $capturedArgs = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GhApi {
            $capturedArgs.Add(($Arguments -join ' '))
            return '[[{"number":42,"tool":{"name":"checkov"},"rule":{"id":"CKV_K8S_21"},"most_recent_instance":{"location":{"path":"fluxcd/dev/deploy.yaml"}},"html_url":"https://example.invalid/42"}]]'
        }

        $alerts = Get-OpenCodeScanAlerts -Org 'my-org' -Repository @('app-alpha') -Tool 'checkov'

        $capturedArgs.Count | Should -Be 1
        $capturedArgs[0] | Should -Match '/repos/my-org/app-alpha/code-scanning/alerts\?state=open&per_page=100&tool_name=checkov'
        $alerts.Count | Should -Be 1
        $alerts[0].Repository | Should -Be 'app-alpha'
        $alerts[0].Number | Should -Be 42
        $alerts[0].RuleId | Should -Be 'CKV_K8S_21'
    }

    It 'requires at least one -RuleId or -PathLike selector' {
        $sample = @(
            [PSCustomObject]@{ Repository = 'app-a'; Number = 1; Tool = 'checkov'; RuleId = 'CKV_K8S_21'; Path = 'a.yaml'; Url = '' }
        )

        { Select-MatchingCodeScanAlerts -Alerts $sample } | Should -Throw '*RuleId*PathLike*'
    }

    It 'filters by RepoPrefix, RepoFilter, Tool, RuleId, and PathLike together' {
        $sample = @(
            [PSCustomObject]@{ Repository = 'app-one'; Number = 1; Tool = 'CodeQL';  RuleId = 'actions/missing-workflow-permissions'; Path = '.github/workflows/ci.yaml'; Url = '' }
            [PSCustomObject]@{ Repository = 'svc-two'; Number = 2; Tool = 'CodeQL';  RuleId = 'actions/unpinned-tag';                 Path = '.github/workflows/cd.yaml'; Url = '' }
            [PSCustomObject]@{ Repository = 'other-x'; Number = 3; Tool = 'CodeQL';  RuleId = 'actions/missing-workflow-permissions'; Path = '.github/workflows/ci.yaml'; Url = '' }
            [PSCustomObject]@{ Repository = 'app-one'; Number = 4; Tool = 'checkov'; RuleId = 'CKV_K8S_14';                           Path = 'fluxcd/base/deploy.yaml';   Url = '' }
            [PSCustomObject]@{ Repository = 'app-one'; Number = 5; Tool = 'checkov'; RuleId = 'CKV_K8S_14';                           Path = 'fluxcd/prod/deploy.yaml';   Url = '' }
        )

        $codeqlMatches = Select-MatchingCodeScanAlerts `
            -Alerts $sample `
            -RepoPrefix @('app-', 'svc-') `
            -Tool 'CodeQL' `
            -RuleId @('actions/missing-workflow-permissions', 'actions/unpinned-tag')

        $codeqlMatches.Count | Should -Be 2
        ($codeqlMatches | ForEach-Object { $_.Number }) | Should -Be @(1, 2)

        $pathMatches = Select-MatchingCodeScanAlerts `
            -Alerts $sample `
            -RepoFilter '^app-' `
            -Tool 'checkov' `
            -RuleId @('CKV_K8S_14') `
            -PathLike @('fluxcd/base/*')

        $pathMatches.Count | Should -Be 1
        $pathMatches[0].Number | Should -Be 4
    }

    It 'supports -WhatIf preview without calling PATCH' {
        Mock Invoke-GhApi { throw 'Should not invoke API during -WhatIf' }

        $sample = @(
            [PSCustomObject]@{ Repository = 'app-one'; Number = 10; Tool = 'CodeQL'; RuleId = 'actions/missing-workflow-permissions'; Path = '.github/workflows/ci.yaml'; Url = '' }
        )

        $result = Invoke-CodeScanAlertDismissal `
            -Org 'my-org' `
            -Alerts $sample `
            -DismissReason "won't fix" `
            -DismissComment 'Preview test' `
            -WhatIf

        $result.Count | Should -Be 1
        $result[0].Status | Should -Be 'WhatIf'
        Should -Invoke Invoke-GhApi -Times 0
    }

    It 'sends PATCH with dismissal reason and comment when executed' {
        $captured = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GhApi {
            $captured.Add(($Arguments -join ' '))
            return '{}'
        }

        $sample = @(
            [PSCustomObject]@{ Repository = 'app-one'; Number = 11; Tool = 'checkov'; RuleId = 'CKV_K8S_21'; Path = 'fluxcd/dev/deploy.yaml'; Url = '' }
        )

        $result = Invoke-CodeScanAlertDismissal `
            -Org 'my-org' `
            -Alerts $sample `
            -DismissReason 'false positive' `
            -DismissComment 'Kustomize sets namespace' `
            -ThrottleLimit 1

        $result.Count | Should -Be 1
        $result[0].Status | Should -Be 'Dismissed'
        $captured.Count | Should -Be 1
        $captured[0] | Should -Match '--method PATCH /repos/my-org/app-one/code-scanning/alerts/11'
        $captured[0] | Should -Match 'state=dismissed'
        $captured[0] | Should -Match 'dismissed_reason=false positive'
        $captured[0] | Should -Match 'dismissed_comment=Kustomize sets namespace'
    }
}
