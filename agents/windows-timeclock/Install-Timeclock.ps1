<#
.SYNOPSIS
  Installs the ICT Asyst LK timeclock agent on a Windows 10/11 PC. Run as administrator,
  while the staff member is signed in to their own Windows account.

.EXAMPLE
  .\Install-Timeclock.ps1 -Email nimal@codexlk.com -ApiKey abc123 -ApiSecret def456 -TrackUsage -ActivityWatchSetup .\activitywatch-v0.14.1-windows-x86_64-setup.exe
  .\Install-Timeclock.ps1 -ConfigFile \\server\share\timeclock-config.json

  Run again to update the script or settings. Uninstall-Timeclock.ps1 removes it.
#>
[CmdletBinding()]
param(
	[string]$Server = 'https://erp.ictasyst.lk',
	[string]$ApiKey,
	[string]$ApiSecret,
	[string]$ConfigFile,
	# The staff member's work e-mail, as on their Employee record in Frappe HR
	[string]$Email,
	# Windows account to track (default: whoever is signed in at the console). Other accounts are ignored.
	[string]$WindowsUser,
	[int]$IdleMinutes = 5,
	[int]$AutoClockOutMinutes = 60,
	[ValidateSet('manual', 'auto')]
	[string]$Mode = 'manual',
	[string]$EmailDomain = '',
	# App and website totals through ActivityWatch
	[switch]$TrackUsage,
	[string]$ActivityWatchSetup,
	# Company-managed PCs only: force-install the browser extension by policy
	[switch]$AddBrowserPolicy
)
$ErrorActionPreference = 'Stop'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
	throw 'Run this from an elevated (administrator) PowerShell.'
}

$AppDir = Join-Path $env:ProgramFiles 'ICTAsyst\Timeclock'
$Root = Join-Path $env:ProgramData 'ICTAsyst\Timeclock'
$Script = Join-Path $AppDir 'Timeclock.ps1'

# Program files: admins only can change the script.
New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'Timeclock.ps1') $Script -Force

# Data folder: everyone signed in can read settings and add to the queue.
foreach ($dir in @($Root, (Join-Path $Root 'queue'), (Join-Path $Root 'users'))) {
	New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
& icacls.exe $Root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
foreach ($sub in @('queue', 'users')) {
	& icacls.exe (Join-Path $Root $sub) /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
}
$log = Join-Path $Root 'timeclock.log'
if (-not (Test-Path $log)) { New-Item -ItemType File -Path $log | Out-Null }
& icacls.exe $log /grant '*S-1-5-32-545:M' | Out-Null

# Settings
$configPath = Join-Path $Root 'config.json'
if ($ConfigFile) {
	Copy-Item $ConfigFile $configPath -Force
} elseif ($ApiKey -and $ApiSecret) {
	if (-not $WindowsUser) { $WindowsUser = (Get-CimInstance Win32_ComputerSystem).UserName }
	if (-not $Email -and -not $EmailDomain) { throw 'Give -Email (the staff member''s work e-mail).' }
	[ordered]@{
		Server      = $Server
		ApiKey      = $ApiKey
		ApiSecret   = $ApiSecret
		Email               = $Email
		WindowsUser         = $WindowsUser
		Mode                = $Mode
		IdleMinutes         = $IdleMinutes
		AutoClockOutMinutes = $AutoClockOutMinutes
		EmailDomain         = $EmailDomain
		TrackUsage          = [bool]$TrackUsage
		UserMap             = @{}
	} | ConvertTo-Json | Set-Content -Path $configPath -Encoding UTF8
} elseif (-not (Test-Path $configPath)) {
	throw 'Give -ApiKey and -ApiSecret, or -ConfigFile.'
}

# ActivityWatch (MPL-2.0, https://activitywatch.net) for app and website time
if ($ActivityWatchSetup) {
	Write-Host 'Installing ActivityWatch...'
	$p = Start-Process -FilePath $ActivityWatchSetup -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/ALLUSERS' -Wait -PassThru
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
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>{0}</ExecutionTimeLimit>
    <Hidden>true</Hidden>
    <StartWhenAvailable>true</StartWhenAvailable>
    <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>
  </Settings>
'@

# 1. Each user's session: watcher started at sign-in, runs as that user.
$watchXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>ICT Asyst LK timeclock: tray Clock in / Clock out.</Description></RegistrationInfo>
  <Triggers><LogonTrigger><Enabled>true</Enabled></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><GroupId>S-1-5-32-545</GroupId><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
$($common -f 'PT0S')
  <Actions Context="Author">$(Get-Action '-Watch')</Actions>
</Task>
"@

# 2. Sign-out: Windows writes Winlogon event 7002 to the System log; SYSTEM records it.
$logoffXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>ICT Asyst LK timeclock: records sign-out.</Description></RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="System"&gt;&lt;Select Path="System"&gt;*[System[Provider[@Name='Microsoft-Windows-Winlogon'] and EventID=7002]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
      <ValueQueries><Value name="UserSid">Event/EventData/Data[@Name='UserSid']</Value></ValueQueries>
    </EventTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
$($common -f 'PT5M')
  <Actions Context="Author">$(Get-Action '-Event logoff -UserSid $(UserSid)')</Actions>
</Task>
"@

# 3. Every 30 minutes and at start-up: send anything left queued (sign-outs at shutdown, offline laptops).
$flushXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>ICT Asyst LK timeclock: sends queued events.</Description></RegistrationInfo>
  <Triggers>
    <BootTrigger><Enabled>true</Enabled><Delay>PT2M</Delay></BootTrigger>
    <TimeTrigger><Enabled>true</Enabled><StartBoundary>2026-01-01T00:00:00</StartBoundary><Repetition><Interval>PT30M</Interval></Repetition></TimeTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
$($common -f 'PT10M')
  <Actions Context="Author">$(Get-Action '-Flush')</Actions>
</Task>
"@

$folder = '\ICT Asyst\'
Register-ScheduledTask -TaskPath $folder -TaskName 'Timeclock session' -Xml $watchXml -Force | Out-Null
Register-ScheduledTask -TaskPath $folder -TaskName 'Timeclock sign-out' -Xml $logoffXml -Force | Out-Null
Register-ScheduledTask -TaskPath $folder -TaskName 'Timeclock send' -Xml $flushXml -Force | Out-Null

Write-Host "Installed for $WindowsUser ($Email). Sign out and in again (or restart) to see the tray icon. Log: $log"
if ($TrackUsage -and -not $AddBrowserPolicy) {
	Write-Host 'For website time, add "ActivityWatch Web Watcher" from the Chrome Web Store in Chrome or Edge.'
}
