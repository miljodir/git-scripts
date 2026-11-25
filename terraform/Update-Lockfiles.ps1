<#
.SYNOPSIS
  Bumps every provider in .terraform.lock.hcl files to the newest version allowed by the constraints recorded in
  each lock block, without running `terraform init` per directory.
  - Versions come from the registry API (pre-releases ignored).
  - Hashes come from one `terraform providers lock` run per needed version set (each provider version is
    downloaded once per -Platform), plus h1 hashes already present in other lock files for the same version.
  - The constraints line is kept as-is; line endings are preserved.
.EXAMPLE
  .\Update-Lockfiles.ps1 -WhatIf                       # show planned bumps, downloads nothing
  .\Update-Lockfiles.ps1                               # apply to C:\appl\repos\adb
  .\Update-Lockfiles.ps1 -Root C:\appl\repos\miljodir\iac -Exclude integrations/github
#>
param(
  [string[]]$Root = @("C:\appl\repos\adb"),
  [string[]]$SourceRoot = @("C:\appl\repos\adb", "C:\appl\repos\miljodir\iac"),
  [string[]]$Platform = @("linux_arm64", "windows_amd64"),
  [string[]]$Exclude = @(),
  [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
$BlockRx = '(?ms)^provider "registry\.terraform\.io/(?<p>[\w-]+/[\w-]+)" \{.*?^\}'

function Get-Locks([string[]]$Paths) {
  Get-ChildItem $Paths -Recurse -Filter .terraform.lock.hcl -File -Force -ErrorAction SilentlyContinue |
    Where-Object FullName -notmatch '\\\.terraform\\'
}
function Get-Field([string]$Block, [string]$Name) { [regex]::Match($Block, "(?m)^\s*$Name\s*=\s*`"([^`"]*)`"").Groups[1].Value }
function ConvertTo-Ver([string]$S) {
  $P = @($S.Split('.') | ForEach-Object { [int]$_ }); while ($P.Count -lt 3) { $P += 0 }
  [version]::new($P[0], $P[1], $P[2])
}
function Test-Constraints([version]$V, [string]$Constraints) {
  foreach ($C in ($Constraints -split ',' | ForEach-Object Trim | Where-Object { $_ })) {
    if ($C -notmatch '^(?<op>~>|>=|<=|!=|>|<|=)?\s*(?<v>\d+(\.\d+){0,2})$') { throw "Unsupported constraint '$C'" }
    $Op = if ($Matches.op) { $Matches.op } else { '=' }
    $Parts = $Matches.v.Split('.').Count; $B = ConvertTo-Ver $Matches.v
    $Ok = switch ($Op) {
      '=' { $V -eq $B } '!=' { $V -ne $B } '>' { $V -gt $B } '>=' { $V -ge $B } '<' { $V -lt $B } '<=' { $V -le $B }
      '~>' {
        $Upper = if ($Parts -eq 3) { [version]::new($B.Major, $B.Minor + 1, 0) } else { [version]::new($B.Major + 1, 0, 0) }
        $V -ge $B -and $V -lt $Upper
      }
    }
    if (-not $Ok) { return $false }
  }
  $true
}
$VersionCache = @{}
function Get-Versions([string]$P) {
  if (-not $VersionCache.ContainsKey($P)) {
    $R = Invoke-RestMethod "https://registry.terraform.io/v1/providers/$P/versions"
    $VersionCache[$P] = @($R.versions.version | Where-Object { $_ -notmatch '-' } | ForEach-Object { ConvertTo-Ver $_ } | Sort-Object -Descending)
  }
  $VersionCache[$P]
}
function Get-RelPath([string]$Path) {
  $R = $Root | Where-Object { $Path.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
  $Path.Substring($R.TrimEnd('\').Length + 1)
}

# 1. Plan
$Held = @{}
$Plan = foreach ($L in Get-Locks $Root) {
  foreach ($M in [regex]::Matches([IO.File]::ReadAllText($L.FullName), $BlockRx)) {
    $P = $M.Groups['p'].Value.ToLower()
    if ($Exclude -contains $P) { continue }
    $Cur = Get-Field $M.Value 'version'; $Con = Get-Field $M.Value 'constraints'
    if ($Cur -match '-') { continue }
    $All = Get-Versions $P
    $Best = $All | Where-Object { Test-Constraints $_ $Con } | Select-Object -First 1
    if (-not $Best) { Write-Warning "$(Get-RelPath $L.FullName): no $P version satisfies '$Con'"; continue }
    if ($Best -ne $All[0]) { $Held["$P (latest $($All[0])) held at $Best by '$Con'"] = 1 }
    if ($Best -le (ConvertTo-Ver $Cur)) { continue }
    [pscustomobject]@{ File = $L.FullName; Provider = $P; From = $Cur; To = "$Best" }
  }
}
$Plan = @($Plan)
$Plan | Group-Object Provider, To | Sort-Object Name |
  Select-Object @{ n = 'Provider -> version'; e = { $_.Name -replace ', ', ' -> ' } }, @{ n = 'Blocks'; e = { $_.Count } }, @{ n = 'From'; e = { ($_.Group.From | Sort-Object -Unique) -join ', ' } } |
  Format-Table -AutoSize | Out-String -Width 250 | Write-Host
$Held.Keys | Sort-Object | ForEach-Object { Write-Host "Constrained: $_" -ForegroundColor Yellow }
if (-not $Plan.Count) { Write-Host "Nothing to bump." -ForegroundColor Cyan; return }
if ($WhatIf) { Write-Host "$(@($Plan.File | Sort-Object -Unique).Count) file(s) would change (WhatIf: nothing downloaded or written)" -ForegroundColor Cyan; return }

# 2. Hashes: one `providers lock` dir per version "round" (a config can only hold one version per provider)
$Hashes = @{}
$ByProvider = @($Plan | Group-Object Provider | ForEach-Object { [pscustomobject]@{ P = $_.Name; V = @($_.Group.To | Sort-Object -Unique) } })
$Rounds = ($ByProvider | ForEach-Object { $_.V.Count } | Measure-Object -Maximum).Maximum
$Tmp = Join-Path $env:TEMP "lockbump-$PID"
try {
  for ($i = 0; $i -lt $Rounds; $i++) {
    $Dir = Join-Path $Tmp $i; New-Item -ItemType Directory $Dir -Force | Out-Null
    $k = 0
    $Req = foreach ($B in $ByProvider | Where-Object { $_.V.Count -gt $i }) { "    p$k = { source = `"$($B.P)`", version = `"= $($B.V[$i])`" }"; $k++ }
    Set-Content "$Dir\versions.tf" "terraform {`n  required_providers {`n$($Req -join "`n")`n  }`n}`n"
    Write-Host "providers lock round $($i + 1)/$Rounds ($k providers x $($Platform.Count) platforms)..." -ForegroundColor DarkGray
    Push-Location $Dir
    try { terraform providers lock @($Platform | ForEach-Object { "-platform=$_" }) | Out-Null; if ($LASTEXITCODE) { throw "terraform providers lock failed in $Dir" } }
    finally { Pop-Location }
    foreach ($M in [regex]::Matches([IO.File]::ReadAllText("$Dir\.terraform.lock.hcl"), $BlockRx)) {
      $Set = [System.Collections.Generic.HashSet[string]]::new()
      [regex]::Matches($M.Value, '"((?:h1|zh):[^"]+)"') | ForEach-Object { [void]$Set.Add($_.Groups[1].Value) }
      $Hashes["$($M.Groups['p'].Value.ToLower())@$(Get-Field $M.Value 'version')"] = $Set
    }
  }
}
finally { Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue }

foreach ($L in Get-Locks $SourceRoot) {
  foreach ($M in [regex]::Matches([IO.File]::ReadAllText($L.FullName), $BlockRx)) {
    $Set = $Hashes["$($M.Groups['p'].Value.ToLower())@$(Get-Field $M.Value 'version')"]
    if ($Set) { [regex]::Matches($M.Value, '"(h1:[^"]+)"') | ForEach-Object { [void]$Set.Add($_.Groups[1].Value) } }
  }
}

# 3. Rewrite
$ByFile = $Plan | Group-Object File
foreach ($F in $ByFile) {
  $To = @{}; $F.Group | ForEach-Object { $To[$_.Provider] = $_.To }
  $Text = [IO.File]::ReadAllText($F.Name)
  $Eol = if ($Text -match "`r`n") { "`r`n" } else { "`n" }
  $New = [regex]::Replace($Text, $BlockRx, {
      param($M)
      $P = $M.Groups['p'].Value.ToLower()
      if (-not $To.ContainsKey($P)) { return $M.Value }
      $Con = [regex]::Match($M.Value, '(?m)^\s*constraints\s*=\s*"([^"]*)"')
      $H = [string[]]@($Hashes["$P@$($To[$P])"]); [Array]::Sort($H, [StringComparer]::Ordinal)
      $Lines = @("provider `"registry.terraform.io/$($M.Groups['p'].Value)`" {", "  version$(if ($Con.Success) { '    ' }) = `"$($To[$P])`"")
      if ($Con.Success) { $Lines += "  constraints = `"$($Con.Groups[1].Value)`"" }
      $Lines += "  hashes = ["
      $Lines += $H | ForEach-Object { "    `"$_`"," }
      $Lines += "  ]", "}"
      $Lines -join $Eol
    })
  [IO.File]::WriteAllText($F.Name, $New)
}
$Plan | Sort-Object File, Provider | Select-Object @{ n = 'File'; e = { Get-RelPath $_.File } }, Provider, From, To |
  Format-Table -AutoSize | Out-String -Width 250 | Write-Host
Write-Host "$($ByFile.Count) file(s) updated" -ForegroundColor Cyan
