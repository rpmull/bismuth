# Installs, reinstalls, upgrades and uninstalls the toolchain from the
# Windows release package in OUT (package.sh's output), the way a user does:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ci\test-install.ps1 out
#
# It leaves the host as it found it: %LOCALAPPDATA% points into a
# temporary directory, so bic installs under it, as does %CLAUDE_CONFIG_DIR%
# (where the Claude Code skill goes), and every bic call gets
# --registry-root, so the Path and the .bi association go to a throwaway
# key under HKCU\Software instead of HKCU\Environment and
# HKCU\Software\Classes (and nothing is broadcast). The script checks that
# the real keys are unchanged at the end.
#
# Steps: install.ps1 from a file:// mirror of the release, `bic install`
# from the unpacked package and from the installed bic, `bic upgrade`
# (up to date; forced, replacing the running bic.exe; a bad checksum), and
# `bic uninstall`, which takes the running bic.exe away too. After each,
# the Path holds the bin directory once, .bi has one association and the
# Claude Code skill is in place; BISMUTH_NO_CLAUDE_SKILL=1 takes it off.
param([string]$Out = 'out')
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$out = (Resolve-Path $Out).Path
$zip = Get-ChildItem -LiteralPath $out -Filter 'bic-*-windows-x86_64.zip' | Select-Object -First 1
if (-not $zip) { throw "no Windows package in $out" }
$ver = $zip.Name -replace '^bic-(.+)-windows-x86_64\.zip$', '$1'
$pkg = "bic-$ver-windows-x86_64"

$id = [guid]::NewGuid().ToString('N')
$work = Join-Path ([IO.Path]::GetTempPath()) "bismuth-ci-$id"
$root = "Software\BismuthCI-$id"
$hk = "HKCU:\$root"

# the host's own Path and .bi association, compared at the end
function Get-RealState {
  $p = (Get-Item -LiteralPath 'HKCU:\Environment').GetValue('Path', $null, 'DoNotExpandEnvironmentNames')
  $bi = Test-Path -LiteralPath 'HKCU:\Software\Classes\.bi'
  $prog = Test-Path -LiteralPath 'HKCU:\Software\Classes\Bismuth.Source'
  "Path=$p .bi=$bi Bismuth.Source=$prog"
}
$before = Get-RealState
$realLocal = $env:LOCALAPPDATA
$realClaude = $env:CLAUDE_CONFIG_DIR

$script:fail = $false
function Bad([string]$m) { Write-Host "FAIL: $m"; $script:fail = $true }
function Step([string]$m) { Write-Host "`n== $m" }
function Get-Value([string]$key, [string]$name) {
  if (-not (Test-Path -LiteralPath $key)) { return $null }
  (Get-Item -LiteralPath $key).GetValue($name, $null, 'DoNotExpandEnvironmentNames')
}
# runs bic with the test registry root and fails on a non-zero exit
function Bic([string]$exe) {
  & $exe @args '--registry-root' $root
  if ($LASTEXITCODE -ne 0) { throw "$exe $args failed ($LASTEXITCODE)" }
}

New-Item -ItemType Directory -Force -Path "$work\mirror\download\v$ver", "$work\bad\v$ver", "$work\local" | Out-Null
$env:LOCALAPPDATA = "$work\local"
$bismuth = "$env:LOCALAPPDATA\Programs\Bismuth"
$bin = "$bismuth\bin"
$env:CLAUDE_CONFIG_DIR = "$work\claude"
$env:BISMUTH_NO_CLAUDE_SKILL = $null
$skill = "$work\claude\skills\bismuth"

Copy-Item -LiteralPath $zip.FullName, "$out\SHA256SUMS" -Destination "$work\mirror\download\v$ver"
Set-Content -LiteralPath "$work\mirror\releases.json" -Encoding ASCII -Value ('[{"tag_name":"v' + $ver + '","draft":false,"prerelease":false}]')
Copy-Item -LiteralPath $zip.FullName -Destination "$work\bad\v$ver"
Get-Content -LiteralPath "$out\SHA256SUMS" | ForEach-Object {
  if ($_ -like "*  $pkg.zip") { ('0' * 64) + "  $pkg.zip" } else { $_ }
} | Set-Content -LiteralPath "$work\bad\v$ver\SHA256SUMS" -Encoding ASCII
$env:BISMUTH_RELEASES_API = ([Uri]"$work\mirror\releases.json").AbsoluteUri
$env:BISMUTH_DOWNLOAD = ([Uri]"$work\mirror\download").AbsoluteUri
$badDownload = ([Uri]"$work\bad").AbsoluteUri

function Check-Installed {
  foreach ($f in 'bic.exe', 'bils.exe', 'bimake.exe') {
    if (-not (Test-Path -LiteralPath "$bin\$f")) { Bad "no $bin\$f" }
  }
  $v = & "$bin\bic.exe" version
  if (-not ($v -contains "installed: bic $ver in $bin")) { Bad "bic version: $v" }
  $p = Get-Value "$hk\Environment" 'Path'
  $n = @($p -split ';' | Where-Object { $_.TrimEnd('\') -eq $bin }).Count
  if ($n -ne 1) { Bad "the test Path holds $bin $n times: $p" }
  $assoc = Get-Value "$hk\Classes\.bi" ''
  if ($assoc -ne 'Bismuth.Source') { Bad ".bi is associated with '$assoc'" }
  $progs = @((Get-Item -LiteralPath "$hk\Classes\.bi\OpenWithProgids").GetValueNames())
  if ($progs.Count -ne 1 -or $progs[0] -ne 'Bismuth.Source') { Bad ".bi OpenWithProgids: $progs" }
  if ((Get-Value "$hk\Classes\.bi" 'PerceivedType') -ne 'text') { Bad '.bi PerceivedType is not text' }
  $run = Get-Value "$hk\Classes\Bismuth.Source\shell\run\command" ''
  if (-not $run -or -not $run.Contains("$bin\bic.exe")) { Bad "Run with bic: $run" }
  $icon = Get-Value "$hk\Classes\Bismuth.Source\DefaultIcon" ''
  if (-not $icon -or -not (Test-Path -LiteralPath $icon)) { Bad "DefaultIcon: $icon" }
  # the package's third_party, beside bin, where the installed bic looks
  $tp = "$bismuth\third_party"
  $want = @(Get-ChildItem -LiteralPath $pkgtp -Recurse -File | ForEach-Object { $_.FullName.Substring($pkgtp.Length) + ' ' + $_.Length })
  $got = @(Get-ChildItem -LiteralPath $tp -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($tp.Length) + ' ' + $_.Length })
  if (Compare-Object $want $got) { Bad "$tp differs from the package's third_party" }
  if (-not (Test-Path -LiteralPath "$skill\SKILL.md") -or -not (Select-String -LiteralPath "$skill\SKILL.md" -Pattern '^name: bismuth$' -Quiet)) { Bad "no Claude Code skill in $skill" }
  if (-not (Test-Path -LiteralPath "$skill\docs\spec.md")) { Bad "the Claude Code skill has no docs\spec.md" }
}

Expand-Archive -LiteralPath $zip.FullName -DestinationPath "$work\pkg"
$pkgtp = "$work\pkg\$pkg\third_party"
if (-not (Test-Path -LiteralPath "$pkgtp\sqlite\sqlite3.c")) { throw "$pkg has no third_party\sqlite\sqlite3.c" }

try {
  Step 'first install with install.ps1'
  & "$repo\scripts\install.ps1" '--registry-root' $root
  Check-Installed
  # and bic runs at once in the terminal that ran install.ps1: its Path holds
  # the bin directory once, and bic is found there. install.ps1 appends the
  # directory, as the registry Path gets it, so on a host with Bismuth
  # installed already (its bin directory earlier on the Path) that bic is
  # found first; the one installed here must still be found after it.
  $entries = @($env:Path -split ';' | Where-Object { $_ -and [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -eq $bin })
  if ($entries.Count -ne 1) { Bad "this terminal's Path holds $bin $($entries.Count) times" }
  $found = @(Get-Command bic -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
  if ($found -notcontains "$bin\bic.exe") {
    Bad "bic in this terminal is not $bin\bic.exe: found $($found -join ', ')"
  } elseif ($found[0] -ne "$bin\bic.exe") {
    Write-Host "note: this host's own bic comes first on the Path: $($found[0])"
  }
  $hash = (Get-FileHash -LiteralPath "$bin\bic.exe").Hash

  Step 'reinstall from the unpacked package'
  # a file the package doesn't have goes with the update
  Set-Content -LiteralPath "$bismuth\third_party\stale" -Value stale
  Bic "$work\pkg\$pkg\bic.exe" install
  Check-Installed

  Step 'reinstall with the installed bic'
  Bic "$bin\bic.exe" install
  Check-Installed
  if ((Get-FileHash -LiteralPath "$bin\bic.exe").Hash -ne $hash) { Bad 'bic.exe changed' }

  Step 'upgrade: already up to date'
  $log = & "$bin\bic.exe" upgrade '--registry-root' $root
  $log | Write-Host
  if (-not ($log -match 'up to date')) { Bad 'upgrade did not find bic up to date' }

  Step 'upgrade --force replaces the running bic.exe'
  # make the installed bic.exe differ from the release's (a byte past the
  # end of the image), so the new one has to take the running one's place
  $f = [IO.File]::Open("$bin\bic.exe", 'Append')
  $f.WriteByte(0)
  $f.Close()
  Bic "$bin\bic.exe" upgrade '--force'
  Check-Installed
  if ((Get-FileHash -LiteralPath "$bin\bic.exe").Hash -ne $hash) { Bad 'upgrade did not replace bic.exe' }
  # the old bic.exe, moved aside while it ran, goes on the next install
  Bic "$bin\bic.exe" install
  $left = @(Get-ChildItem -LiteralPath $bin -Force | Where-Object { $_.Name -notin 'bic.exe', 'bils.exe', 'bimake.exe' })
  if ($left.Count -ne 0) { Bad "left in bin: $($left.Name)" }

  Step 'upgrade with a bad checksum is refused'
  $good = $env:BISMUTH_DOWNLOAD
  $env:BISMUTH_DOWNLOAD = $badDownload
  # (its error message on stderr must not stop this script)
  & { $ErrorActionPreference = 'Continue'; & "$bin\bic.exe" upgrade '--force' '--registry-root' $root }
  if ($LASTEXITCODE -eq 0) { Bad 'upgrade installed a package that fails its checksum' }
  $refused = $false
  try { & "$repo\scripts\install.ps1" '--registry-root' $root } catch { Write-Host $_; $refused = $true }
  if (-not $refused) { Bad 'install.ps1 installed a package that fails its checksum' }
  $env:BISMUTH_DOWNLOAD = $good
  Check-Installed

  Step 'BISMUTH_NO_CLAUDE_SKILL=1 takes the Claude Code skill off'
  $env:BISMUTH_NO_CLAUDE_SKILL = '1'
  Bic "$bin\bic.exe" install
  $env:BISMUTH_NO_CLAUDE_SKILL = $null
  if (Test-Path -LiteralPath $skill) { Bad "BISMUTH_NO_CLAUDE_SKILL=1 left $skill" }
  Bic "$work\pkg\$pkg\bic.exe" install
  Check-Installed

  Step 'uninstall with the installed bic.exe'
  Bic "$bin\bic.exe" uninstall
  if (Test-Path -LiteralPath $skill) { Bad "$skill is still there" }
  if (Test-Path -LiteralPath $bismuth) { Bad "$bismuth is still there: $(Get-ChildItem -Recurse -Force $bismuth)" }
  $p = Get-Value "$hk\Environment" 'Path'
  if ($p -and ($p -split ';' | Where-Object { $_.TrimEnd('\') -eq $bin })) { Bad "Path still holds $bin" }
  if (Test-Path -LiteralPath "$hk\Classes\Bismuth.Source") { Bad 'Bismuth.Source is still registered' }
  if (Test-Path -LiteralPath "$hk\Classes\.bi") { Bad 'the .bi key is still there' }

  Step 'uninstall again is harmless'
  Bic "$work\pkg\$pkg\bic.exe" uninstall
} catch {
  Bad "$_"
} finally {
  $env:LOCALAPPDATA = $realLocal
  $env:CLAUDE_CONFIG_DIR = $realClaude
  Remove-Item -LiteralPath $hk -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

$after = Get-RealState
if ($after -ne $before) { Bad "the host's own settings changed:`n  before: $before`n  after:  $after" }
if (Test-Path -LiteralPath $hk) { Bad "$hk was not removed" }
if ($script:fail) {
  Write-Host "`n::error::install checks failed"
  exit 1
}
Write-Host "`ninstall, reinstall, upgrade and uninstall: ok"
