# Installs the Bismuth toolchain (bic and bils) on Windows from a release on
# https://git.philab.io/ryan/bismuth/releases:
#
#   irm https://git.philab.io/ryan/bismuth/raw/main/scripts/install.ps1 | iex
#
# It downloads the Windows package, checks it against the release's
# SHA256SUMS and runs `bic.exe install`, which puts bic in
# %LOCALAPPDATA%\Programs\Bismuth\bin, adds that to your user Path (and to
# this terminal's, so bic runs here at once), registers .bi files and puts
# the package's Claude Code skill for Bismuth in
# %USERPROFILE%\.claude\skills\bismuth so Claude Code knows the language. Run
# as a file, its arguments go to bic install:
#
#   .\install.ps1 --no-register
#
#   $env:BISMUTH_VERSION = '0.1.30'   install that release instead of the latest
#   $env:BISMUTH_NO_CLAUDE_SKILL = '1'
#                                     leave out the Claude Code skill
#   $env:BISMUTH_RELEASES_API, $env:BISMUTH_DOWNLOAD
#                                     a mirror: the releases list (JSON) and the
#                                     base of the files, at <download>/<tag>/<file>;
#                                     file:// URLs work
#
# Works in Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$api = if ($env:BISMUTH_RELEASES_API) { $env:BISMUTH_RELEASES_API } else { 'https://git.philab.io/api/v1/repos/ryan/bismuth/releases' }
$dl = if ($env:BISMUTH_DOWNLOAD) { $env:BISMUTH_DOWNLOAD.TrimEnd('/') } else { 'https://git.philab.io/ryan/bismuth/releases/download' }

function Get-BismuthFile([string]$Url, [string]$Dest) {
  if ($Url -like 'file:*') {
    Copy-Item -LiteralPath ([Uri]$Url).LocalPath -Destination $Dest
  } else {
    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Dest
  }
}

if (-not [Environment]::Is64BitOperatingSystem) { throw 'bic needs 64-bit Windows' }
# x64, and Windows 11 on Arm, which runs x64 programs
$plat = 'windows-x86_64'
$installArgs = @($args)

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('bismuth-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  if ($env:BISMUTH_VERSION) {
    $tag = 'v' + $env:BISMUTH_VERSION.TrimStart('v')
  } else {
    $list = Join-Path $tmp 'releases.json'
    Get-BismuthFile $api $list
    $releases = Get-Content -Raw -LiteralPath $list | ConvertFrom-Json
    $tag = $releases |
      Where-Object { -not $_.draft -and -not $_.prerelease -and $_.tag_name -match '^v\d+\.\d+(\.\d+)?(-[0-9A-Za-z.]+)?$' } |
      Sort-Object -Descending -Property `
        @{ Expression = { [version]($_.tag_name.Substring(1) -replace '-.*$', '') } },
        @{ Expression = { $_.tag_name -notmatch '-' } } |
      Select-Object -First 1 -ExpandProperty tag_name
    if (-not $tag) { throw "no releases listed at $api" }
  }
  $ver = $tag.Substring(1)
  $pkg = "bic-$ver-$plat"
  Write-Host "bismuth: installing bic $ver for $plat"

  $sums = Join-Path $tmp 'SHA256SUMS'
  Get-BismuthFile "$dl/$tag/SHA256SUMS" $sums
  $want = Get-Content -LiteralPath $sums | ForEach-Object {
    $f = -split $_
    if ($f.Count -eq 2 -and $f[1].TrimStart('*') -eq "$pkg.zip") { $f[0].ToLower() }
  } | Select-Object -First 1
  if (-not $want) { throw "SHA256SUMS of $tag has no $pkg.zip" }
  $zip = Join-Path $tmp "$pkg.zip"
  Get-BismuthFile "$dl/$tag/$pkg.zip" $zip
  $got = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLower()
  if ($got -ne $want) { throw "$pkg.zip has SHA-256 $got, but SHA256SUMS says $want; not installing it" }
  Write-Host "bismuth: checked $pkg.zip against SHA256SUMS"

  Expand-Archive -LiteralPath $zip -DestinationPath $tmp
  $bic = Join-Path $tmp "$pkg\bic.exe"
  if (-not (Test-Path -LiteralPath $bic)) { throw "$pkg.zip has no bic.exe" }
  & $bic install @installArgs
  if ($LASTEXITCODE -ne 0) { throw "bic install failed ($LASTEXITCODE)" }

  # bic install puts the bin directory on the Path in the registry, which
  # terminals opened afterwards read; this one (where irm | iex runs) keeps the
  # Path it started with, so the directory goes on its Path too
  $bin = $null
  $keepPath = $false
  for ($i = 0; $i -lt $installArgs.Count; $i++) {
    $a = [string]$installArgs[$i]
    if ($a -match '^--?no-modify-path(=true)?$') { $keepPath = $true }
    elseif ($a -match '^--?system(=true)?$') { if (-not $bin) { $bin = Join-Path $env:ProgramFiles 'Bismuth\bin' } }
    elseif ($a -match '^--?prefix=(.+)$') { $bin = Join-Path $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Matches[1]) 'bin' }
    elseif ($a -match '^--?prefix$' -and $i + 1 -lt $installArgs.Count) { $i++; $bin = Join-Path $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath([string]$installArgs[$i]) 'bin' }
  }
  if (-not $bin) {
    $local = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME 'AppData\Local' }
    $bin = Join-Path $local 'Programs\Bismuth\bin'
  }
  $onPath = @($env:Path -split ';' | Where-Object { $_ -and [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -eq $bin.TrimEnd('\') }).Count -gt 0
  if (-not $keepPath -and -not $onPath -and (Test-Path -LiteralPath (Join-Path $bin 'bic.exe'))) {
    $env:Path = $env:Path.TrimEnd(';') + ';' + $bin
    Write-Host "bismuth: added $bin to this terminal's Path too; bic works here now"
  }
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
