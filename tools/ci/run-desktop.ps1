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
$quoted = @('"' + $Exe + '"') + ($Rest | ForEach-Object { '"' + $_ + '"' })
$cmd = Join-Path $dir 'run.cmd'
Set-Content -Path $cmd -Encoding ASCII -Value @(
    '@echo off',
    ($quoted -join ' ') + ' > "' + $log + '" 2>&1',
    'echo %errorlevel% > "' + $done + '"'
)
$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument ('/c "' + $cmd + '"')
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
    if (Test-Path $done) {
        $code = [int]((Get-Content $done | Select-Object -First 1).Trim())
    } else {
        Write-Output "run-desktop: $Exe did not finish in the desktop session (is the user logged on?)"
    }
} finally {
    Unregister-ScheduledTask -TaskName $id -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
}
exit $code
