<#
.SYNOPSIS
  Renames hyphenated Terraform resource/data/module names to snake_case, updates references
  and writes moved blocks (resources and modules) to moved.tf in each affected directory.
.EXAMPLE
  .\Convert-HyphenNames.ps1 -Root C:\appl\repos\adb -WhatIf
.EXAMPLE
  .\Convert-HyphenNames.ps1 -Root C:\appl\repos\miljodir\iac -RepoList wl-minside, wl-gis
#>
param(
  [string[]]$Root = @("C:\appl\repos\adb", "C:\appl\repos\miljodir\iac"),
  [string[]]$RepoList,
  [string[]]$ExcludeRepos,
  [switch]$WhatIf
)

$DeclRx = '^\s*(?:(resource|data)\s+"([^"]+)"\s+"([A-Za-z_][\w-]*-[\w-]*)"|(module)\s+"([A-Za-z_][\w-]*-[\w-]*)")'
$Summary = [System.Collections.Generic.List[object]]::new()

foreach ($R in $Root) {
  $Repos = Get-ChildItem $R -Directory | Where-Object {
    $_.Name -match '^(wl|cp)-' -and
    (-not $RepoList -or $_.Name -in $RepoList) -and
    (-not $ExcludeRepos -or $_.Name -notin $ExcludeRepos)
  }
  foreach ($Repo in $Repos) {
    $Dirs = Get-ChildItem $Repo.FullName -Recurse -Filter *.tf -File |
      Where-Object FullName -notmatch '\\\.terraform\\' | Group-Object DirectoryName

    foreach ($Dir in $Dirs) {
      $Files = @($Dir.Group)
      $Texts = @{}
      foreach ($F in $Files) { $Texts[$F.FullName] = [IO.File]::ReadAllText($F.FullName) }
      $All = $Texts.Values -join "`n"

      $Renames = [System.Collections.Generic.List[object]]::new()
      foreach ($M in [regex]::Matches($All, $DeclRx, 'Multiline')) {
        if ($M.Groups[4].Success) {
          $Old = $M.Groups[5].Value; $New = $Old -replace '-', '_'
          $Renames.Add([pscustomobject]@{ Kind = "module"; Type = ""; Old = $Old; New = $New
              OldAddr = "module.$Old"; NewAddr = "module.$New" })
        } else {
          $Kind = $M.Groups[1].Value; $Type = $M.Groups[2].Value
          $Old = $M.Groups[3].Value; $New = $Old -replace '-', '_'
          $Prefix = if ($Kind -eq "data") { "data.$Type" } else { $Type }
          $Renames.Add([pscustomobject]@{ Kind = $Kind; Type = $Type; Old = $Old; New = $New
              OldAddr = "$Prefix.$Old"; NewAddr = "$Prefix.$New" })
        }
      }
      $Renames = @($Renames | Sort-Object OldAddr -Unique)
      if (-not $Renames) { continue }

      # Skip renames that would collide with an existing declaration
      $Renames = @($Renames | Where-Object {
          $Collide = if ($_.Kind -eq "module") { "module\s+`"$([regex]::Escape($_.New))`"" }
                     else { "$($_.Kind)\s+`"$([regex]::Escape($_.Type))`"\s+`"$([regex]::Escape($_.New))`"" }
          if ($All -match "(?m)^\s*$Collide") { Write-Warning "$($Dir.Name): $($_.NewAddr) already exists, skipping"; $false } else { $true }
        })

      foreach ($F in $Files) {
        $Text = $Texts[$F.FullName]
        $Eol = if ($Text -match "`r`n") { "`r`n" } else { "`n" }
        $Lines = $Text -split "`r?`n"
        $InMoved = $false; $Depth = 0; $Changed = $false
        for ($i = 0; $i -lt $Lines.Count; $i++) {
          $L = $Lines[$i]
          # Leave existing moved blocks untouched so earlier moves keep chaining correctly
          if (-not $InMoved -and $L -match '^\s*moved\s*\{') { $InMoved = $true; $Depth = 0 }
          if ($InMoved) {
            $Depth += ([regex]::Matches($L, '\{')).Count - ([regex]::Matches($L, '\}')).Count
            if ($Depth -le 0) { $InMoved = $false }
            continue
          }
          $N = $L
          foreach ($Rn in $Renames) {
            if ($Rn.Kind -eq "module") {
              $N = $N -replace "^(\s*module\s+`")$([regex]::Escape($Rn.Old))(`")", "`${1}$($Rn.New)`${2}"
            } else {
              $N = $N -replace "^(\s*$($Rn.Kind)\s+`"$([regex]::Escape($Rn.Type))`"\s+`")$([regex]::Escape($Rn.Old))(`")", "`${1}$($Rn.New)`${2}"
            }
            $N = $N -replace "(?<![\w.-])$([regex]::Escape($Rn.OldAddr))(?![\w-])", $Rn.NewAddr
          }
          if ($N -ne $L) { $Lines[$i] = $N; $Changed = $true }
        }
        if ($Changed -and -not $WhatIf) { [IO.File]::WriteAllText($F.FullName, ($Lines -join $Eol)) }
      }

      $Moves = @($Renames | Where-Object Kind -ne "data")
      if ($Moves) {
        $MovedPath = Join-Path $Dir.Name "moved.tf"
        $Block = ($Moves | ForEach-Object { "moved {`n  from = $($_.OldAddr)`n  to   = $($_.NewAddr)`n}`n" }) -join "`n"
        if (-not $WhatIf) {
          if (Test-Path $MovedPath) {
            $Existing = [IO.File]::ReadAllText($MovedPath)
            $Eol = if ($Existing -match "`r`n") { "`r`n" } else { "`n" }
            $Sep = if ($Existing.TrimEnd().Length) { "$Eol" } else { "" }
            [IO.File]::WriteAllText($MovedPath, $Existing.TrimEnd() + $Eol + $Sep + ($Block -replace "`n", $Eol))
          } else {
            [IO.File]::WriteAllText($MovedPath, $Block)
          }
        }
      }

      foreach ($Rn in $Renames) {
        $Summary.Add([pscustomobject]@{ Repo = $Repo.Name; Dir = $Dir.Name.Substring($Repo.FullName.Length + 1)
            From = $Rn.OldAddr; To = $Rn.NewAddr; Moved = ($Rn.Kind -ne "data") })
      }
    }
  }
}

$Summary | Format-Table -AutoSize | Out-String -Width 250 | Write-Host
Write-Host ("{0} rename(s), {1} moved block(s){2}" -f $Summary.Count, @($Summary | Where-Object Moved).Count, $(if ($WhatIf) { " (WhatIf: nothing written)" })) -ForegroundColor Cyan
