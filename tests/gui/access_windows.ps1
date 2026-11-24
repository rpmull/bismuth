# UI Automation client for tests/gui/access_windows.bi: starts the program
# ($Program, built from it), finds its window, prints its tree as UI
# Automation shows it (control type, name, the patterns' state), then
# toggles Sound, sets Volume to 7, types into Name, focuses it, expands
# Details and invokes Save, reading back what the program did after each,
# and last prints the program's own output. UI Automation needs a desktop:
# tools/ci/check-gui.sh runs this in the logged-in session
# (run-desktop.ps1) from session 0. Output in access_windows.out.
param([Parameter(Mandatory = $true)][string]$Program)
$ErrorActionPreference = 'Stop'
$progOut = [System.IO.Path]::GetTempFileName()
$prog = Start-Process -FilePath $Program -RedirectStandardOutput $progOut -PassThru
$ProcId = $prog.Id
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]

$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $ProcId)
$win = $null
for ($i = 0; $i -lt 100 -and $null -eq $win; $i++) {
    $win = $AE::RootElement.FindFirst($Scope::Children, $cond)
    if ($null -eq $win) { Start-Sleep -Milliseconds 100 }
}
if ($null -eq $win) { 'no window'; $prog.Kill(); exit 1 }

function Find([string]$name) {
    $c = New-Object System.Windows.Automation.PropertyCondition($AE::NameProperty, $name)
    for ($i = 0; $i -lt 50; $i++) {
        $e = $win.FindFirst($Scope::Descendants, $c)
        if ($null -ne $e) { return $e }
        Start-Sleep -Milliseconds 100
    }
    throw "no element named $name"
}

# Until runs a check every 50 ms, three seconds at most.
function Until([scriptblock]$check) {
    for ($i = 0; $i -lt 60; $i++) {
        if (& $check) { return $true }
        Start-Sleep -Milliseconds 50
    }
    $false
}

function Describe($e, [int]$depth) {
    $c = $e.Current
    $line = ('  ' * $depth) + $c.ControlType.ProgrammaticName.Replace('ControlType.', '') + ' "' + $c.Name + '"'
    $p = $null
    if ($e.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { $line += ' toggle=' + $p.Current.ToggleState }
    if ($e.TryGetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern, [ref]$p)) { $line += ' range=' + $p.Current.Value + '/' + $p.Current.Maximum }
    if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$p)) { $line += ' value="' + $p.Current.Value + '"' }
    if ($e.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$p)) { $line += ' ' + $p.Current.ExpandCollapseState }
    if ($e.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$p)) { $line += ' invoke' }
    $line
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $k = $walker.GetFirstChild($e)
    while ($null -ne $k) {
        Describe $k ($depth + 1)
        $k = $walker.GetNextSibling($k)
    }
}

# the window's content: the root's children (the window itself is the host's)
$walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$k = $walker.GetFirstChild($win)
while ($null -ne $k) {
    Describe $k 0
    $k = $walker.GetNextSibling($k)
}

$save = Find 'Save'
$r = $save.Current.BoundingRectangle
$hit = $AE::FromPoint((New-Object System.Windows.Point(($r.X + 3), ($r.Y + 3))))
'Save is ' + [int]$r.Width + ' pixels wide, and the element at its corner is Save: ' + ($hit.Current.Name -eq 'Save')

$sound = Find 'Sound'
$sound.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
'Sound toggled on: ' + (Until { (Find 'Sound').GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq 'On' })

$vol = Find 'Volume'
$vol.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern).SetValue(7)
'Volume set to 7: ' + (Until { (Find 'Volume').GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern).Current.Value -eq 7 })

$name = Find 'Name'
$name.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('hello')
'Name set: ' + (Until { (Find 'Name').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value -eq 'hello' })
$name.SetFocus()
'Name has the focus: ' + (Until { (Find 'Name').Current.HasKeyboardFocus })

$details = Find 'Details'
$details.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
'Details expanded, its child: ' + (Until { $null -ne $win.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::NameProperty, 'Version 1'))) })

(Find 'Save').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
'Save invoked'
$prog.WaitForExit(30000) | Out-Null
'--- the program:'
Get-Content $progOut
Remove-Item $progOut
# UI Automation's client threads can keep PowerShell from exiting
[Environment]::Exit(0)
