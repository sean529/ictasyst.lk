# Removes the ICT Asyst Agent tasks and settings. Run as administrator (the setup's
# uninstaller runs it). ActivityWatch is left installed; remove it from Settings > Apps if wanted.
$ErrorActionPreference = 'Continue'
$Root = Join-Path $env:ProgramData 'ICTAsyst\Agent'

Get-ScheduledTask -TaskPath '\ICT Asyst\' -ErrorAction SilentlyContinue |
	Where-Object { $_.TaskName -like 'Agent*' -or $_.TaskName -like 'Timeclock*' } | ForEach-Object {
		Stop-ScheduledTask -InputObject $_ -ErrorAction SilentlyContinue
		Unregister-ScheduledTask -InputObject $_ -Confirm:$false
	}
# Stop the tray app in every session (anything still queued is sent at the next start if reinstalled).
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
	Where-Object { $_.CommandLine -like '*Agent.ps1*-Watch*' -or $_.CommandLine -like '*Timeclock.ps1*-Watch*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

foreach ($key in 'HKLM:\SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist',
	'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist') {
	if (Test-Path $key) {
		(Get-Item $key).Property | Where-Object { (Get-ItemPropertyValue $key $_) -like 'nglaklhklhcoonedhgnpgddginnjdadi*' } |
			ForEach-Object { Remove-ItemProperty -Path $key -Name $_ }
	}
}
Remove-Item $Root -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:ProgramData 'ICTAsyst\Timeclock') -Recurse -Force -ErrorAction SilentlyContinue
Write-Host 'ICT Asyst Agent removed.'
