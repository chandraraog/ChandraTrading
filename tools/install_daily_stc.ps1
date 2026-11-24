$ErrorActionPreference = 'Stop'
if ((Get-TimeZone).Id -ne 'India Standard Time') { throw 'Set Windows timezone to India Standard Time before installing.' }
$scriptPath = Join-Path $PSScriptRoot 'run_daily_stc.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $scriptPath + '"') -WorkingDirectory (Split-Path $PSScriptRoot -Parent)
$trigger = New-ScheduledTaskTrigger -Daily -At '06:30'
$principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -WakeToRun -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName 'ChandraTrading Daily STC A' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Start a fresh live STC A session at 06:30 IST, preserving existing exposure.' -Force | Select-Object TaskName,State
