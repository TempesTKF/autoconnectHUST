param(
    [string]$TaskName = "AutoConnectHUST",
    [string]$ScriptPath = "$PSScriptRoot\autologin.ps1",
    [switch]$RunAtStartup,
    [int]$StartupDelaySeconds = 20
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $ScriptPath)) {
    throw "autologin script not found: $ScriptPath"
}

$quotedScriptPath = '"' + $ScriptPath + '"'
$arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $quotedScriptPath"
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $arg -WorkingDirectory $PSScriptRoot

$triggers = @()
if ($RunAtStartup) {
    $startupTrigger = New-ScheduledTaskTrigger -AtStartup
    if ($StartupDelaySeconds -gt 0) {
        $startupTrigger.Delay = "PT${StartupDelaySeconds}S"
    }
    $triggers += $startupTrigger
    $triggers += New-ScheduledTaskTrigger -AtLogOn
}
else {
    $triggers += New-ScheduledTaskTrigger -AtLogOn
}

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -MultipleInstances IgnoreNew
$principalHigh = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
$principalLimited = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited

try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principalHigh -Description "Auto login for campus network portal" -Force | Out-Null
    Write-Output "Scheduled task created/updated: $TaskName"
}
catch {
    Write-Output "Create task with highest privilege failed, retrying without highest privilege..."
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principalLimited -Description "Auto login for campus network portal" -Force | Out-Null
    Write-Output "Scheduled task created/updated: $TaskName"
}

if ($RunAtStartup) {
    Write-Output "Task uses both startup + logon triggers (startup delay ${StartupDelaySeconds}s)."
}
Write-Output "You can test immediately with: Start-ScheduledTask -TaskName `"$TaskName`""
