# Left in the old ...\ICTAsyst\Timeclock folder by the 1.2.0 setup. A tray app from 1.1.0 or older
# restarts itself through this file after an update; it starts the renamed agent instead.
# The "Agent update" task removes this folder once nothing runs from it.
param([switch]$Watch, [switch]$Update)
$agent = Join-Path (Split-Path $PSScriptRoot -Parent) 'Agent\Agent.ps1'
if ($Watch -and (Test-Path $agent)) {
	$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
	Start-Process -FilePath "$env:SystemRoot\System32\conhost.exe" -ArgumentList @(
		'--headless', "`"$ps`"", '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
		'-File', "`"$agent`"", '-Watch')
}
