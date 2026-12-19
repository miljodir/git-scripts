BeforeAll {
    $script:command = Join-Path $PSScriptRoot 'Update-CodeScanAlert.ps1'
    function New-Alert($repo, $path, $rule, $tool = 'Checkov') {
        @{
            repository = @{ full_name = $repo }
            most_recent_instance = @{ location = @{ path = $path } }
            rule = @{ id = $rule }
            tool = @{ name = $tool }
            number = 7
        }
    }
    function gh {
        Set-Variable -Scope 1 -Name LASTEXITCODE -Value $stub.exitCode
        if ('PATCH' -in $args) {
            $stub.patches += ($args -join ' ')
        }
        else {
            $stub.request = $args -join ' '
            $stub.response
        }
    }
}

Describe 'Update-CodeScanAlert' {
    BeforeEach {
        $stub = @{ exitCode = 0; patches = @() }
        $pages = @(
            ,@(
                New-Alert 'miljodir/cp-demo' 'platform/dev/sub/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/wl-demo' 'platform/production/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/wl-demo' 'platform/dev/main.tf' 'CKV_AZURE_41'
                New-Alert 'miljodir/wl-demo' 'platform/test/main.tf' 'CKV_AZURE_41'
                New-Alert 'miljodir/wl-demo' 'platform/test/main.tf' 'CKV_AZURE_110'
                New-Alert 'miljodir/wl-demo' 'platform/test/main.tf' 'CKV2_AZURE_40'
                New-Alert 'miljodir/wl-demo' 'platform/test/main.tf' 'CKV_AZURE_35'
                New-Alert 'miljodir/wl-demo' 'platform/test/main.tf' 'CKV_AZURE_206'
                New-Alert 'miljodir/wl-demo' 'platform/notdev/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/wl-demo' 'platform/dev/../test/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/other' 'platform/dev/main.tf' 'CKV_AZURE_33'
            )
            ,@(
                New-Alert 'miljodir/wl-sandbox' 'platform/dev/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/wl-sandbox' 'platform/modules/main.tf' 'CKV_AZURE_33'
                New-Alert 'miljodir/wl-sandbox' 'platform/dev/main.tf' 'AVD-AZU-0017' 'Trivy'
                New-Alert 'miljodir/wl-sandbox' 'platform/test/main.tf' 'AVD-AZU-0017' 'Trivy'
                New-Alert 'miljodir/wl-sandbox' 'platform/test/main.tf' 'AVD-AZU-0040' 'Trivy'
                New-Alert 'miljodir/wl-sandbox' 'platform/test/main.tf' 'AVD-AZU-0016' 'Trivy'
                New-Alert 'miljodir/wl-sandbox' 'platform/production/main.tf' 'AVD-AZU-0040' 'Trivy'
            )
        )
        $stub.response = ConvertTo-Json -InputObject $pages -Depth 8
    }

    It 'previews only eligible Checkov results across pages' {
        $preview = & $script:command -Tool Checkov
        $preview.Rule | Should -Be @('CKV_AZURE_41', 'CKV_AZURE_206', 'CKV_AZURE_33')
        $preview.Path | Should -Not -Contain 'platform/production/main.tf'
        $preview.Rule | Should -Not -Contain 'CKV_AZURE_110'
        $preview.Rule | Should -Not -Contain 'CKV2_AZURE_40'
        $preview.Repository | Should -Not -Contain 'miljodir/cp-demo'
        $stub.patches | Should -HaveCount 0
    }

    It 'only applies matching Trivy exceptions' {
        $results = & $script:command -Tool Trivy -Apply
        $results.Rule | Should -Be @('AVD-AZU-0017', 'AVD-AZU-0040')
        $results.Rule | Should -Not -Contain 'AVD-AZU-0016'
        $results.Path | Should -Not -Contain 'platform/production/main.tf'
        $stub.patches | Should -HaveCount 2
        $stub.patches[0] | Should -Match '/repos/miljodir/wl-sandbox/code-scanning/alerts/7'
    }

    It 'uses the repository endpoint when one is specified' {
        $results = & $script:command -Tool Checkov -Repository wl-demo
        $stub.request | Should -Match '/repos/miljodir/wl-demo/code-scanning/alerts'
        ($results | Measure-Object).Count | Should -Be 2
    }

    It 'stops on a failed query before patching' {
        $stub.exitCode = 1
        { & $script:command -Tool Checkov -Apply } | Should -Throw '*retrieve*'
        $stub.patches | Should -HaveCount 0
    }
}
