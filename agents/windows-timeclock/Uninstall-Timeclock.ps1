# Removes the ICT Asyst LK timeclock agent. Run as administrator.
# Anything still queued is sent first; -KeepData leaves C:\ProgramData\ICTAsyst\Timeclock in place.
param([switch]$KeepData)
$ErrorActionPreference = 'Continue'
$AppDir = Join-Path $env:ProgramFiles 'ICTAsyst\Timeclock'
$Root = Join-Path $env:ProgramData 'ICTAsyst\Timeclock'
if (Test-Path "$AppDir\Timeclock.ps1") { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$AppDir\Timeclock.ps1" -Flush }
Get-ScheduledTask -TaskPath '\ICT Asyst\' -ErrorAction SilentlyContinue |
	Where-Object TaskName -like 'Timeclock*' | ForEach-Object {
		Stop-ScheduledTask -InputObject $_ -ErrorAction SilentlyContinue
		Unregister-ScheduledTask -InputObject $_ -Confirm:$false
	}
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
	Where-Object CommandLine -like '*Timeclock.ps1*-Watch*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Remove-Item $AppDir -Recurse -Force -ErrorAction SilentlyContinue
if (-not $KeepData) { Remove-Item $Root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host 'Timeclock removed.'
