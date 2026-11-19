# Runs a program in the logged-in user's desktop session and prints its
# output; exits with its exit code (124 when it could not run there).
#
#   powershell -File tools/ci/run-desktop.ps1 C:\path\prog.exe [args...]
#
# CI runners and ssh run in session 0, which has no desktop: windows open
# but nothing can be presented (DXGI_ERROR_NOT_CURRENTLY_AVAILABLE, Vulkan
# swapchains fail). A scheduled task with an interactive logon for the
# desktop's user runs in that user's session instead, with no password;
# it runs only while the user is logged on.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
$ErrorActionPreference = 'Stop'
$id = 'bismuth-desktop-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
# beside the program, where the desktop's user can write too
$dir = Join-Path (Split-Path -Parent $Exe) $id
New-Item -ItemType Directory -Path $dir | Out-Null
$log = Join-Path $dir 'out.txt'
$done = Join-Path $dir 'exit.txt'
$err = Join-Path $dir 'err.txt'
# the program runs from a PowerShell script (a cmd.exe action exits 1
# before running anything in that session). Start-Process, not &:
# PowerShell doesn't wait for a GUI-subsystem program (bic build --gui or
# --app) started with &, and leaves no exit code for it.
function Quote([string]$x) { "'" + $x.Replace("'", "''") + "'" }
# Windows command-line quoting for the program's own arguments
function CmdArg([string]$x) { if ($x -eq '' -or $x -match '[\s"]') { '"' + $x.Replace('"', '\"') + '"' } else { $x } }
$cmdline = ($Rest | ForEach-Object { CmdArg $_ }) -join ' '
$run = Join-Path $dir 'run.ps1'
$startArgs = "-FilePath $(Quote $Exe) -PassThru -NoNewWindow -RedirectStandardOutput $(Quote $log) -RedirectStandardError $(Quote $err)"
if ($cmdline) { $startArgs += " -ArgumentList $(Quote $cmdline)" }
# reading Handle before waiting keeps the exit code (Windows PowerShell 5.1
# otherwise reports none for a process started with redirected output)
Set-Content -Path $run -Value @(
    "`$p = Start-Process $startArgs",
    "`$null = `$p.Handle",
    "`$p.WaitForExit()",
    "Set-Content -Path $(Quote $done) -Value `$p.ExitCode"
)
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $run + '"')
# the desktop's user: the owner of an explorer.exe outside session 0 (the
# runner itself may be SYSTEM or another account)
$user = $null
foreach ($p in Get-CimInstance Win32_Process -Filter "Name='explorer.exe'") {
    if ($p.SessionId -gt 0) {
        $o = Invoke-CimMethod -InputObject $p -MethodName GetOwner
        if ($o.ReturnValue -eq 0) { $user = $o.Domain + '\' + $o.User; break }
    }
}
if (-not $user) { Write-Output 'run-desktop: no one is logged on to a desktop'; exit 124 }
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName $id -Action $action -Principal $principal -Settings $settings -Force | Out-Null
$code = 124
try {
    Start-ScheduledTask -TaskName $id
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Test-Path $done) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    if (Test-Path $log) { Get-Content $log }
    if (Test-Path $err) { Get-Content $err }
    if (Test-Path $done) {
        $first = Get-Content $done | Select-Object -First 1
        if ($first -and $first.Trim() -match '^-?\d+$') {
            $code = [int]$first.Trim()
        } else {
            Write-Output "run-desktop: $Exe left no exit code"
        }
    } else {
        Write-Output "run-desktop: $Exe did not finish in the desktop session (is the user logged on?)"
    }
} finally {
    Unregister-ScheduledTask -TaskName $id -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
}
exit $code
