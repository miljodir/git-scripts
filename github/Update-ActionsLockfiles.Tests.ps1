BeforeAll {
    $script:command = Join-Path $PSScriptRoot 'Update-ActionsLockfiles.ps1'

    function gh {
        $joined = $args -join ' '
        $stub.calls += $joined
        if ($args[0] -eq 'extension' -and $args[1] -eq 'list') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return 'gh actions-lock	github/gh-actions-lock	v0.4.1'
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/actions/checkout/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v7.0.1', 'v6.0.0')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/azure/login/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            # Backport patch v2.3.2 published after v3.1.1 (would fool /releases/latest)
            return @('v2.3.2', 'v3.1.1', 'v3.0.0', 'v4.0.0-rc.1')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/github/codeql-action/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v4.39.3', 'v3.30.0')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/someorg/tag-only/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @()
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/someorg/tag-only/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v1.0.0', 'v2.3.0', 'v3.0.0-beta.1')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/someorg/no-major-tag/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v1.2.3')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/hashicorp/setup-terraform/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v4.0.1', 'v4.0.0')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/azure/use-kubelogin/releases?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @('v1.3', 'v1.2')
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/actions/checkout/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'v7.0.1 3d3c42e5aac5ba805825da76410c181273ba90b1',
                'v7 3d3c42e5aac5ba805825da76410c181273ba90b1'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/azure/login/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'v3.1.1 dd104cccd42cbd608de2c6d3d0c5822097a29b4e',
                'v3 dd104cccd42cbd608de2c6d3d0c5822097a29b4e'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/hashicorp/setup-terraform/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'v4.0.1 dfe3c3f87815947d99a8997f908cb6525fc44e9e',
                'v4 dfe3c3f87815947d99a8997f908cb6525fc44e9e'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/azure/use-kubelogin/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            # Stale v1 points to older v1.2 commit, not v1.3
            return @(
                'v1.3 0ce7c36141aa27d4934872cf00b0120804c98a29',
                'v1 76597ae0fcbaace21b05e13a2cbf8daee2c6e820'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/someorg/no-major-tag/tags?per_page=100') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'v1.2.3 1111111111111111111111111111111111111111',
                'v0.36.0 2222222222222222222222222222222222222222'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -like 'repos/*/git/ref/tags/*') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 1
            return $null
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/example-org/workflow-templates/contents/.github/workflows/reusable.yaml?ref=reusable%2Fv1') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'name: Reusable',
                'on: workflow_call',
                'jobs:',
                '  plan:',
                '    permissions:',
                '      contents: read # checkout',
                '      id-token: write',
                '    runs-on: ubuntu-latest',
                '  comment:',
                '    permissions:',
                '      contents: write',
                '      pull-requests: write',
                '    runs-on: ubuntu-latest'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -eq 'repos/example-org/workflow-templates/contents/.github/workflows/unscoped-scan.yaml?ref=v1') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return @(
                'name: Unscoped Scan',
                'on: workflow_call',
                'jobs:',
                '  scan:',
                '    runs-on: ubuntu-latest',
                '    steps:',
                '      - uses: actions/checkout@v7',
                '      - uses: github/codeql-action/upload-sarif@v4'
            )
        }
        if ($args[0] -eq 'api' -and $args[1] -like 'repos/*/contents/.github/workflows/*') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 1
            return $null
        }
        if ($args[0] -eq 'actions-lock') {
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            if ('--no-fix' -in $args) {
                return '{"valid":false,"findings":[]}'
            }
            if ('--verify' -notin $args) {
                Set-Content -Path '.github/workflows/actions.lock' -Value "version: 'v0.0.3'`n"
            }
            return ''
        }
        Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
        return ''
    }
}

Describe 'Update-ActionsLockfiles' {
    BeforeEach {
        $stub = @{ calls = @() }
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null

        foreach ($name in @('wl-app', 'cp-platform', 'terraform-mod', 'other-repo')) {
            $repoDir = Join-Path $script:root $name
            New-Item -ItemType Directory -Path (Join-Path $repoDir '.git') -Force | Out-Null
            if ($name -ne 'cp-platform') {
                $wfDir = Join-Path $repoDir '.github\workflows'
                New-Item -ItemType Directory -Path $wfDir -Force | Out-Null
            }
        }

        $sampleWorkflow = @"
name: CI
on: push
jobs:
  call-reusable:
    uses: example-org/workflow-templates/.github/workflows/reusable.yaml@reusable/v1
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: azure/login@v2.3.2
      - uses: github/codeql-action/init@v3 # keep comment
      - uses: someorg/tag-only@v1.2.0
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      - uses: ./local-action
      - uses: docker://alpine:3.20
"@
        Set-Content -Path (Join-Path $script:root 'wl-app\.github\workflows\ci.yml') -Value $sampleWorkflow
        Set-Content -Path (Join-Path $script:root 'terraform-mod\.github\workflows\ci.yml') -Value $sampleWorkflow
        Set-Content -Path (Join-Path $script:root 'other-repo\.github\workflows\ci.yml') -Value $sampleWorkflow
    }

    It 'processes all repos by default, supports -Prefix filtering, bumps major versions, preserves reusable/SHA/local refs, and runs gh actions-lock' {
        foreach ($name in @('wl-app', 'terraform-mod', 'other-repo')) {
            $dir = Join-Path $script:root $name
            Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
            git -C $dir init --quiet
            git -C $dir config user.email test@example.com
            git -C $dir config user.name Test
            git -C $dir add .
            git -C $dir commit -m init --quiet
        }

        $filtered = @(& $script:command -Root $script:root -Prefix @('wl-', 'cp-', 'terraform-') -WhatIf)
        $filtered.Repository | Should -Be @('cp-platform', 'terraform-mod', 'wl-app')

        $stub.calls = @()
        $results = @(& $script:command -Root $script:root)

        $results.Repository | Should -Be @('cp-platform', 'other-repo', 'terraform-mod', 'wl-app')
        ($results | Where-Object Repository -eq 'cp-platform').Status | Should -Be 'Skipped (no workflows)'

        $wl = $results | Where-Object Repository -eq 'wl-app'
        $wl.Status | Should -Be 'Updated'
        $wl.Bumps | Should -Be 4
        $wl.LockfileValid | Should -BeTrue

        $updated = Get-Content -Raw (Join-Path $script:root 'wl-app\.github\workflows\ci.yml')
        $updated | Should -Match 'actions/checkout@v7'
        $updated | Should -Match 'azure/login@v3'
        $updated | Should -Match 'github/codeql-action/init@v4 # keep comment'
        $updated | Should -Match 'someorg/tag-only@v2'
        $updated | Should -Match 'reusable\.yaml@reusable/v1'
        $updated | Should -Match 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1'
        $updated | Should -Match 'uses: \./local-action'
        $updated | Should -Match 'uses: docker://alpine:3\.20'

        Test-Path (Join-Path $script:root 'wl-app\.github\workflows\actions.lock') | Should -BeTrue

        # Releases API should have been cached across wl-app and terraform-mod
        ($stub.calls | Where-Object { $_ -like 'api repos/actions/checkout/releases?per_page=100*' }).Count | Should -Be 1
    }

    It 'writes nothing in -WhatIf mode' {
        $before = Get-Content -Raw (Join-Path $script:root 'wl-app\.github\workflows\ci.yml')
        $results = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -WhatIf -AddMissingPermissions)

        $results.Count | Should -Be 1
        $results[0].Status | Should -Be 'WhatIf'
        $results[0].Bumps | Should -Be 4
        $results[0].PermissionsAdded | Should -Be 1
        (Get-Content -Raw (Join-Path $script:root 'wl-app\.github\workflows\ci.yml')) | Should -Be $before
        Test-Path (Join-Path $script:root 'wl-app\.github\workflows\actions.lock') | Should -BeFalse
    }

    It 'adds inferred workflow permissions when -AddMissingPermissions is set and skips already-scoped or reusable workflows' {
        $dir = Join-Path $script:root 'wl-app'
        $wfDir = Join-Path $dir '.github\workflows'

        Set-Content -Path (Join-Path $wfDir 'webhook.yml') -Value @"
name: Webhook
on:
  repository_dispatch:
    types: [webhook]
jobs:
  ping:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"@

        Set-Content -Path (Join-Path $wfDir 'already-top.yml') -Value @"
name: Already Top
on: push
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
"@

        Set-Content -Path (Join-Path $wfDir 'already-jobs.yml') -Value @"
name: Already Jobs
on: push
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7
"@

        Set-Content -Path (Join-Path $wfDir 'reusable.yml') -Value @"
name: Reusable
on:
  workflow_call:
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"@

        Set-Content -Path (Join-Path $wfDir 'local-scoped.yml') -Value @"
name: Local Scoped Reusable
on:
  workflow_call:
permissions:
  packages: read
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"@

        Set-Content -Path (Join-Path $wfDir 'call-only.yml') -Value @"
name: Call Scoped Reusable
on: push
jobs:
  plan:
    uses: example-org/workflow-templates/.github/workflows/reusable.yaml@reusable/v1
"@

        Set-Content -Path (Join-Path $wfDir 'call-unscoped.yml') -Value @"
name: Call Unscoped Reusable
on: push
jobs:
  scan:
    uses: example-org/workflow-templates/.github/workflows/unscoped-scan.yaml@v1
"@

        Set-Content -Path (Join-Path $wfDir 'call-local.yml') -Value @"
name: Call Local Reusable
on: push
jobs:
  local:
    uses: ./.github/workflows/local-scoped.yml
"@

        Set-Content -Path (Join-Path $wfDir 'call-missing.yml') -Value @"
name: Call Missing Reusable
on: push
jobs:
  missing:
    uses: private-org/other-repo/.github/workflows/missing.yaml@v1
"@

        Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
        git -C $dir init --quiet
        git -C $dir config user.email test@example.com
        git -C $dir config user.name Test
        git -C $dir add .
        git -C $dir commit -m init --quiet

        $results = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -AddMissingPermissions -WarningAction SilentlyContinue)

        $results.Count | Should -Be 1
        $results[0].PermissionsAdded | Should -Be 6
        # call-only.yml, call-local.yml, and ci.yml (now job-scoped) resolved cleanly without review;
        # call-unscoped.yml inferred from actions; call-missing.yml could not be fetched.
        ($results[0].PermissionsReview -split ', ' | Sort-Object) | Should -Be @('call-missing.yml', 'call-unscoped.yml')

        $webhook = Get-Content -Raw (Join-Path $wfDir 'webhook.yml')
        $webhook | Should -Match '(?m)^permissions: \{\}\r?\n\r?\njobs:'

        # ci.yml has 2 jobs and needs write scopes, so it gets top-level permissions: {} and per-job minimal scopes
        $ci = Get-Content -Raw (Join-Path $wfDir 'ci.yml')
        $ci | Should -Match '(?m)^permissions: \{\}\r?\n\r?\njobs:'
        $ci | Should -Match '(?m)^  build:\r?\n    permissions:\r?\n      contents: read\r?\n      id-token: write\r?\n'
        $ci | Should -Match '(?m)^  call-reusable:\r?\n    permissions:\r?\n      contents: write\r?\n      id-token: write\r?\n      pull-requests: write\r?\n'

        $callOnly = Get-Content -Raw (Join-Path $wfDir 'call-only.yml')
        $callOnly | Should -Match '(?m)^permissions:\r?\n  contents: write\r?\n  id-token: write\r?\n  pull-requests: write\r?\n\r?\njobs:'

        $callUnscoped = Get-Content -Raw (Join-Path $wfDir 'call-unscoped.yml')
        $callUnscoped | Should -Match '(?m)^permissions:\r?\n  contents: read\r?\n  actions: read\r?\n  security-events: write\r?\n\r?\njobs:'

        $callLocal = Get-Content -Raw (Join-Path $wfDir 'call-local.yml')
        $callLocal | Should -Match '(?m)^permissions:\r?\n  packages: read\r?\n\r?\njobs:'

        $callMissing = Get-Content -Raw (Join-Path $wfDir 'call-missing.yml')
        $callMissing | Should -Match '(?m)^permissions: \{\}\r?\n\r?\njobs:'

        $alreadyTop = Get-Content -Raw (Join-Path $wfDir 'already-top.yml')
        ([regex]::Matches($alreadyTop, '(?m)^permissions:')).Count | Should -Be 1

        $alreadyJobs = Get-Content -Raw (Join-Path $wfDir 'already-jobs.yml')
        $alreadyJobs | Should -Not -Match '(?m)^permissions:'

        $reusable = Get-Content -Raw (Join-Path $wfDir 'reusable.yml')
        $reusable | Should -Not -Match '(?m)^permissions:'
    }

    It 'unpins minor/patch and SHA-with-comment refs to maintained major tags when -UnpinToMajor is set and passes --no-narrow' {
        $dir = Join-Path $script:root 'wl-app'
        $wfDir = Join-Path $dir '.github\workflows'

        Set-Content -Path (Join-Path $wfDir 'ci.yml') -Value @"
name: CI
on: push
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@7.0.1
      - uses: actions/checkout@v7.0.1 # keep comment
      - uses: azure/login@v3.1.1
      - uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
      - uses: azure/use-kubelogin@0ce7c36141aa27d4934872cf00b0120804c98a29 # v1.3
      - uses: someorg/no-major-tag@2222222222222222222222222222222222222222 # v0.36.0
      - uses: someorg/no-major-tag@v1.2.3
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      - uses: someorg/no-major-tag@3333333333333333333333333333333333333333 # main
"@

        Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
        git -C $dir init --quiet
        git -C $dir config user.email test@example.com
        git -C $dir config user.name Test
        git -C $dir add .
        git -C $dir commit -m init --quiet

        # Dry run first: writes nothing, reports exact unpin count
        $before = Get-Content -Raw (Join-Path $wfDir 'ci.yml')
        $whatIf = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -UnpinToMajor -WhatIf -WarningAction SilentlyContinue)
        $whatIf[0].Unpinned | Should -Be 6
        (Get-Content -Raw (Join-Path $wfDir 'ci.yml')) | Should -Be $before

        $stub.calls = @()
        $results = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -UnpinToMajor -WarningAction SilentlyContinue)

        $results.Count | Should -Be 1
        $results[0].Status | Should -Be 'Updated'
        $results[0].Unpinned | Should -Be 6

        $updated = Get-Content -Raw (Join-Path $wfDir 'ci.yml')
        $updated | Should -Match '- uses: actions/checkout@v7\r?\n'
        $updated | Should -Match '- uses: actions/checkout@v7 # keep comment'
        $updated | Should -Match '- uses: azure/login@v3\r?\n'
        $updated | Should -Match '- uses: hashicorp/setup-terraform@v4\r?\n'
        # Stale v1 on azure/use-kubelogin must NOT downgrade to @v1; falls back to verified @v1.3
        $updated | Should -Match '- uses: azure/use-kubelogin@v1\.3\r?\n'
        $updated | Should -Match '- uses: someorg/no-major-tag@v0\.36\.0\r?\n'
        $updated | Should -Match '- uses: someorg/no-major-tag@v1\.2\.3'
        # Bare SHA without tag comment and `# main` SHA stay untouched
        $updated | Should -Match 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1'
        $updated | Should -Match 'someorg/no-major-tag@3333333333333333333333333333333333333333 # main'

        # Must invoke gh actions-lock with --no-narrow so major refs are preserved
        ($stub.calls | Where-Object { $_ -eq 'actions-lock --no-interactive --no-narrow' }).Count | Should -Be 1
    }

    It 'supports -ZizmorFix (safe default) and -ZizmorFixMode all|unsafe-only' {
        $dir = Join-Path $script:root 'wl-app'
        Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
        git -C $dir init --quiet
        git -C $dir config user.email test@example.com
        git -C $dir config user.name Test
        git -C $dir add .
        git -C $dir commit -m init --quiet

        $zizmorCalls = [System.Collections.Generic.List[string]]::new()
        function zizmor {
            $zizmorCalls.Add($args -join ' ')
            Set-Variable -Scope 1 -Name LASTEXITCODE -Value 0
            return '[]'
        }

        # -ZizmorFix defaults to --fix=safe
        $null = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -SkipMajorBump -ZizmorFix)
        $zizmorCalls | Should -Contain '--fix=safe --collect=workflows,actions .'

        # -ZizmorFixMode all enables fixing even without -ZizmorFix
        $zizmorCalls.Clear()
        $null = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -SkipMajorBump -ZizmorFixMode all -RunZizmor)
        $zizmorCalls | Should -Contain '--fix=all --collect=workflows,actions .'
        $zizmorCalls | Should -Contain '--format=json --collect=workflows,actions .'

        # -WhatIf must not run zizmor --fix
        $zizmorCalls.Clear()
        $null = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -SkipMajorBump -ZizmorFixMode all -WhatIf)
        ($zizmorCalls | Where-Object { $_ -like '--fix=*' }).Count | Should -Be 0
    }

    It 'tightens multi-job top-level write permissions when -FixExcessivePermissions is set' {
        $dir = Join-Path $script:root 'wl-app'
        $wfDir = Join-Path $dir '.github\workflows'

        Set-Content -Path (Join-Path $wfDir 'multi-write.yml') -Value @"
name: Multi Write
on: push
permissions:
  contents: read
  id-token: write

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
  lint:
    permissions:
      contents: read
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
"@

        Set-Content -Path (Join-Path $wfDir 'single-write.yml') -Value @"
name: Single Write
on: push
permissions:
  contents: read
  id-token: write
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
"@

        Set-Content -Path (Join-Path $wfDir 'multi-readonly.yml') -Value @"
name: Multi Readonly
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo a
  b:
    runs-on: ubuntu-latest
    steps:
      - run: echo b
"@

        Set-Content -Path (Join-Path $wfDir 'write-all.yml') -Value @"
name: Write All
on: push
permissions: write-all
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo a
  b:
    runs-on: ubuntu-latest
    steps:
      - run: echo b
"@

        Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
        git -C $dir init --quiet
        git -C $dir config user.email test@example.com
        git -C $dir config user.name Test
        git -C $dir add .
        git -C $dir commit -m init --quiet

        # Dry run reports fix without modifying files
        $before = Get-Content -Raw (Join-Path $wfDir 'multi-write.yml')
        $whatIf = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -SkipMajorBump -FixExcessivePermissions -WhatIf -WarningAction SilentlyContinue)
        $whatIf[0].PermissionsFixed | Should -Be 1
        (Get-Content -Raw (Join-Path $wfDir 'multi-write.yml')) | Should -Be $before

        $results = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -SkipMajorBump -FixExcessivePermissions -WarningAction SilentlyContinue)
        $results[0].PermissionsFixed | Should -Be 1

        $multiWrite = Get-Content -Raw (Join-Path $wfDir 'multi-write.yml')
        $multiWrite | Should -Match '(?m)^permissions: \{\}\r?\n\r?\njobs:'
        $multiWrite | Should -Match '(?m)^  deploy:\r?\n    permissions:\r?\n      contents: read\r?\n      id-token: write\r?\n    runs-on: ubuntu-latest'
        # lint already had tighter job-level permissions; must be preserved without duplication
        ([regex]::Matches($multiWrite, '(?m)^    permissions:')).Count | Should -Be 2
        $multiWrite | Should -Match '(?m)^  lint:\r?\n    permissions:\r?\n      contents: read\r?\n    runs-on: ubuntu-latest'

        # Single-job write, multi-job read-only, and write-all remain unchanged
        (Get-Content -Raw (Join-Path $wfDir 'single-write.yml')) | Should -Match '(?m)^permissions:\r?\n  contents: read\r?\n  id-token: write'
        (Get-Content -Raw (Join-Path $wfDir 'multi-readonly.yml')) | Should -Match '(?m)^permissions:\r?\n  contents: read'
        (Get-Content -Raw (Join-Path $wfDir 'write-all.yml')) | Should -Match '(?m)^permissions: write-all'
    }

    It 'bumps major versions and unpins refs inside .github/actions/**/action.y*ml' {
        $dir = Join-Path $script:root 'wl-app'
        $actDir = Join-Path $dir '.github\actions\fetch-token'
        New-Item -ItemType Directory -Path $actDir -Force | Out-Null

        Set-Content -Path (Join-Path $actDir 'action.yaml') -Value @"
name: Fetch Token
runs:
  using: composite
  steps:
    - uses: actions/checkout@v3
    - uses: azure/login@v3.1.1
    - uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
"@

        Remove-Item -LiteralPath (Join-Path $dir '.git') -Recurse -Force
        git -C $dir init --quiet
        git -C $dir config user.email test@example.com
        git -C $dir config user.name Test
        git -C $dir add .
        git -C $dir commit -m init --quiet

        # Dry run must not modify action.yaml
        $before = Get-Content -Raw (Join-Path $actDir 'action.yaml')
        $whatIf = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -UnpinToMajor -WhatIf -WarningAction SilentlyContinue)
        (Get-Content -Raw (Join-Path $actDir 'action.yaml')) | Should -Be $before

        $results = @(& $script:command -Root $script:root -RepoFilter '^wl-app$' -UnpinToMajor -WarningAction SilentlyContinue)
        $results[0].Status | Should -Be 'Updated'

        $updated = Get-Content -Raw (Join-Path $actDir 'action.yaml')
        $updated | Should -Match '- uses: actions/checkout@v7\r?\n'
        $updated | Should -Match '- uses: azure/login@v3\r?\n'
        $updated | Should -Match '- uses: hashicorp/setup-terraform@v4\r?\n'
    }
}
