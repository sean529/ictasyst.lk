<#
.SYNOPSIS
  Sets up the ICT Asyst Agent on a Windows 10/11 PC. The setup .exe runs this for you;
  run it by hand (as administrator) only when installing from the folder.

.EXAMPLE
  .\Install-Agent.ps1 -TenantId <tenant> -ClientId <app id> -TrackUsage -ActivityWatchSetup .\activitywatch-setup.exe
#>
[CmdletBinding()]
param(
	[string]$Server = 'https://erp.ictasyst.lk',
	[Parameter(Mandatory)] [string]$TenantId,
	[Parameter(Mandatory)] [string]$ClientId,
	[int]$IdleMinutes = 5,
	[int]$AutoClockOutMinutes = 60,
	[ValidateSet('manual', 'auto')]
	[string]$Mode = 'manual',
	# App and website time through ActivityWatch
	[switch]$TrackUsage,
	[string]$ActivityWatchSetup,
	# Company-managed PCs only: force-install the browser extension by policy
	[switch]$AddBrowserPolicy,
	# Only install updates signed with this certificate (thumbprint), once installers are code-signed
	[string]$SignerThumbprint = ''
)
$ErrorActionPreference = 'Stop'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
	throw 'Run this from an elevated (administrator) PowerShell.'
}

# The agent runs from wherever this script is (the setup .exe puts both in Program Files).
$AppDir = $PSScriptRoot
$Script = Join-Path $AppDir 'Agent.ps1'
$Root = Join-Path $env:ProgramData 'ICTAsyst\Agent'

# Settings: read by everyone, changed by admins only. No passwords or keys are stored here:
# each person signs in with Microsoft and gets their own device key, kept in their profile.
New-Item -ItemType Directory -Force -Path $Root | Out-Null
& icacls.exe $Root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
[ordered]@{
	Server              = $Server
	TenantId            = $TenantId
	ClientId            = $ClientId
	Mode                = $Mode
	IdleMinutes         = $IdleMinutes
	AutoClockOutMinutes = $AutoClockOutMinutes
	TrackUsage          = [bool]$TrackUsage
	SignerThumbprint    = $SignerThumbprint
} | ConvertTo-Json | Set-Content -Path (Join-Path $Root 'config.json') -Encoding UTF8

# ActivityWatch (MPL-2.0, https://activitywatch.net), only if it is not there already.
$awInstalled = @("$env:ProgramFiles\ActivityWatch\aw-qt.exe", "${env:ProgramFiles(x86)}\ActivityWatch\aw-qt.exe") |
	Where-Object { $_ -and (Test-Path $_) }
if ($ActivityWatchSetup -and (Test-Path $ActivityWatchSetup) -and -not $awInstalled) {
	Write-Host 'Installing ActivityWatch...'
	$p = Start-Process -FilePath $ActivityWatchSetup -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait -PassThru
	if ($p.ExitCode -ne 0) { throw "ActivityWatch setup failed with exit code $($p.ExitCode)" }
}
if ($TrackUsage -and $AddBrowserPolicy) {
	# Force-install the ActivityWatch Web Watcher in Chrome and Edge (Chrome Web Store id).
	# Browsers only honour this on PCs joined to Entra ID / a domain or managed by Intune.
	$ext = 'nglaklhklhcoonedhgnpgddginnjdadi;https://clients2.google.com/service/update2/crx'
	foreach ($key in 'HKLM:\SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist',
		'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist') {
		New-Item -Path $key -Force | Out-Null
		$values = (Get-Item $key).Property
		if (-not ($values | Where-Object { (Get-ItemPropertyValue $key $_) -like 'nglaklhklhcoonedhgnpgddginnjdadi*' })) {
			$n = 1
			while ($values -contains "$n") { $n++ }
			New-ItemProperty -Path $key -Name "$n" -Value $ext -PropertyType String -Force | Out-Null
		}
	}
}

# Hidden PowerShell: conhost --headless stops a console window flashing up.
$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$conhost = "$env:SystemRoot\System32\conhost.exe"
function Get-Action([string]$Arguments) {
	$line = "--headless `"$ps`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" $Arguments"
	return "<Exec><Command>$conhost</Command><Arguments>$([Security.SecurityElement]::Escape($line))</Arguments></Exec>"
}

$common = @'
  <Settings>
    <MultipleInstancesPolicy>{1}</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>{0}</ExecutionTimeLimit>
    <Hidden>true</Hidden>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>{2}</RunOnlyIfNetworkAvailable>
    <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>
  </Settings>
'@

# 1. The tray app in each user's session, started at sign-in, running as that user.
$watchXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>ICT Asyst Agent: tray Clock in / Clock out.</Description></RegistrationInfo>
  <Triggers><LogonTrigger><Enabled>true</Enabled></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><GroupId>S-1-5-32-545</GroupId><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
$($common -f 'PT0S', 'Parallel', 'false')
  <Actions Context="Author">$(Get-Action '-Watch')</Actions>
</Task>
"@

# 2. Updates: 5 minutes after start-up and every 12 hours, as SYSTEM.
$updateXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>ICT Asyst Agent: installs new versions published in the HR system.</Description></RegistrationInfo>
  <Triggers>
    <BootTrigger><Enabled>true</Enabled><Delay>PT5M</Delay></BootTrigger>
    <TimeTrigger><Enabled>true</Enabled><StartBoundary>2026-01-01T09:00:00</StartBoundary><Repetition><Interval>PT12H</Interval></Repetition></TimeTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
$($common -f 'PT30M', 'IgnoreNew', 'true')
  <Actions Context="Author">$(Get-Action '-Update')</Actions>
</Task>
"@

$folder = '\ICT Asyst\'
Register-ScheduledTask -TaskPath $folder -TaskName 'Agent session' -Xml $watchXml -Force | Out-Null
Register-ScheduledTask -TaskPath $folder -TaskName 'Agent update' -Xml $updateXml -Force | Out-Null

# Up to 1.1.0 the agent was named Timeclock. Remove its tasks (not stopped: an update may be running
# from one), its uninstall entry and its files. The setup leaves a hand-over Timeclock.ps1 in the old
# folder for a tray app that is still running; the Agent update task deletes the folder later.
Get-ScheduledTask -TaskPath $folder -ErrorAction SilentlyContinue | Where-Object TaskName -like 'Timeclock*' |
	ForEach-Object { Unregister-ScheduledTask -InputObject $_ -Confirm:$false -ErrorAction SilentlyContinue }
Remove-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ICTAsystTimeclock' -Recurse -Force -ErrorAction SilentlyContinue
$oldApp = Join-Path (Split-Path $AppDir -Parent) 'Timeclock'
if (Test-Path $oldApp) {
	Get-ChildItem $oldApp -Force | Where-Object { $_.Name -notin 'Timeclock.ps1', 'version.txt' } |
		Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}
$oldData = Join-Path $env:ProgramData 'ICTAsyst\Timeclock'
Remove-Item (Join-Path $oldData 'config.json') -Force -ErrorAction SilentlyContinue

Write-Host 'ICT Asyst Agent set up. It starts at each sign-in; sign in with your work Microsoft account from the tray icon.'
