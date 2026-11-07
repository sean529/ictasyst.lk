<#
.SYNOPSIS
  ICT Asyst LK timeclock agent. Records when staff sign in, lock, unlock, go idle and
  sign out, and sends those times to Frappe HR as Employee Checkins.

.DESCRIPTION
  What it records: event type (logon, lock, unlock, idle, active, logoff), the time,
  the computer name and the user's work e-mail.

  When TrackUsage is on in config.json, it also sends daily totals from ActivityWatch
  (open source, runs on the PC): minutes per app (e.g. excel.exe) and per website
  domain (e.g. docs.google.com). Window titles and full web addresses stay on the PC.
  No keystrokes or screenshots are recorded.

  -Watch          runs for the whole session (started by the logon task). Sends "logon",
                  then checks every 15 seconds for lock/unlock and idle/active.
  -Event logoff   sent by the SYSTEM task when Windows logs a sign-out (Winlogon 7002).
  -Flush          sends anything still queued.

  Events are queued as files and sent in batches, so nothing is lost when the PC is
  offline; the original times are kept.
#>
[CmdletBinding()]
param(
	[switch]$Watch,
	[ValidateSet('logon', 'logoff', 'lock', 'unlock', 'idle', 'active', 'shutdown')]
	[string]$Event,
	[string]$UserSid,
	[switch]$Flush
)

$ErrorActionPreference = 'Stop'
$Root = Join-Path $env:ProgramData 'ICTAsyst\Timeclock'
$QueueDir = Join-Path $Root 'queue'
$UsersDir = Join-Path $Root 'users'
$LogFile = Join-Path $Root 'timeclock.log'

function Write-Log([string]$Message) {
	try {
		$line = '{0:u} [{1}] {2}' -f (Get-Date).ToUniversalTime(), $env:USERNAME, $Message
		Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
		$item = Get-Item $LogFile -ErrorAction SilentlyContinue
		if ($item -and $item.Length -gt 1MB) { Move-Item $LogFile "$LogFile.old" -Force -ErrorAction SilentlyContinue }
	} catch { }
}

function Get-Config {
	$config = Get-Content (Join-Path $Root 'config.json') -Raw | ConvertFrom-Json
	if (-not $config.IdleMinutes) { $config | Add-Member IdleMinutes 15 -Force }
	if ($null -eq $config.TrackUsage) { $config | Add-Member TrackUsage $false -Force }
	return $config
}

function Get-MySid { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

function Resolve-MyEmail($Config) {
	# 1. explicit map in config ("DOMAIN\user" or "user" -> e-mail)
	$account = "$env:USERDOMAIN\$env:USERNAME"
	if ($Config.UserMap) {
		foreach ($key in @($account, $env:USERNAME)) {
			$hit = $Config.UserMap.PSObject.Properties[$key]
			if ($hit) { return $hit.Value.ToLower() }
		}
	}
	# 2. Entra ID / domain sign-in name
	try {
		$upn = (& whoami.exe /upn 2>$null | Out-String).Trim()
		if ($upn -match '^[^@\s]+@[^@\s]+$') { return $upn.ToLower() }
	} catch { }
	# 3. username@EmailDomain
	if ($Config.EmailDomain) { return ("{0}@{1}" -f $env:USERNAME, $Config.EmailDomain).ToLower() }
	return $null
}

function Add-QueuedEvent([string]$Name, [string]$Email, [datetime]$When) {
	if (-not $Email) { Write-Log "no e-mail for $env:USERNAME, '$Name' not recorded"; return }
	$body = [ordered]@{
		event  = $Name
		email  = $Email
		time   = $When.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
		device = $env:COMPUTERNAME
	} | ConvertTo-Json -Compress
	$file = Join-Path $QueueDir ('{0:D19}-{1}.json' -f $When.ToUniversalTime().Ticks, [guid]::NewGuid().ToString('N'))
	[IO.File]::WriteAllText($file, $body)
	Write-Log "queued $Name for $Email"
}

function Send-Queue($Config) {
	# One sender at a time per PC. If the lock can't be opened (made by another account),
	# send anyway: the server ignores check-ins it already has.
	$mutex = $null
	try { $mutex = New-Object Threading.Mutex($false, 'Global\ICTAsystTimeclockFlush') } catch { }
	try {
		if ($mutex) {
			try { if (-not $mutex.WaitOne(0)) { $mutex.Dispose(); $mutex = $null; return } }
			catch [Threading.AbandonedMutexException] { }
		}
		[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
		$uri = $Config.Server.TrimEnd('/') + '/api/method/ictasyst_lk.hr.timeclock_api.log_events'
		$headers = @{ Authorization = "token $($Config.ApiKey):$($Config.ApiSecret)" }
		while ($true) {
			$files = @(Get-ChildItem $QueueDir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 200)
			if ($files.Count -eq 0) { return }
			$events = @()
			$sent = @()
			foreach ($f in $files) {
				try { $events += (Get-Content $f.FullName -Raw | ConvertFrom-Json); $sent += $f }
				catch { Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue }  # unreadable
			}
			if ($events.Count -eq 0) { continue }
			$json = @{ events = $events } | ConvertTo-Json -Depth 4 -Compress
			try {
				$reply = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -ContentType 'application/json' `
					-Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 30 -UseBasicParsing
			} catch {
				Write-Log "send failed, will retry: $($_.Exception.Message)"
				return
			}
			$result = $reply.message
			foreach ($s in @($result.skipped)) {
				if ($s -and $s.reason -notmatch '^repeat of|^already stored') {
					Write-Log ("skipped by server: {0} ({1})" -f ($events[$s.index] | ConvertTo-Json -Compress), $s.reason)
				}
			}
			Write-Log ("sent {0}, stored {1}" -f $events.Count, $result.stored)
			$sent | ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
		}
	} finally {
		if ($mutex) {
			try { $mutex.ReleaseMutex() } catch { }
			$mutex.Dispose()
		}
	}
}

Add-Type -ErrorAction SilentlyContinue -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TimeclockIdle {
	[StructLayout(LayoutKind.Sequential)]
	struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
	[DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
	[DllImport("kernel32.dll")] static extern uint GetTickCount();
	public static uint IdleMilliseconds() {
		LASTINPUTINFO info = new LASTINPUTINFO();
		info.cbSize = (uint)Marshal.SizeOf(info);
		if (!GetLastInputInfo(ref info)) return 0;
		return unchecked(GetTickCount() - info.dwTime);
	}
}
'@

# ---- App and website totals from ActivityWatch (runs in the user's session) ----

$AwUrl = 'http://localhost:5600/api/0'
$Browsers = @('chrome.exe', 'msedge.exe', 'firefox.exe', 'brave.exe', 'opera.exe', 'vivaldi.exe',
	'Chrome.exe', 'MSEdge.exe', 'Firefox.exe')

function Start-ActivityWatch {
	$session = (Get-Process -Id $PID).SessionId
	if (Get-Process -Name aw-qt -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }) { return }
	$candidates = @(
		"$env:ProgramFiles\ActivityWatch\aw-qt.exe",
		"${env:ProgramFiles(x86)}\ActivityWatch\aw-qt.exe",
		"$env:LOCALAPPDATA\Programs\ActivityWatch\aw-qt.exe"
	)
	$exe = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
	if ($exe) { Start-Process -FilePath $exe; Write-Log "started ActivityWatch" }
	else { Write-Log "ActivityWatch not installed" }
}

function Get-DayUsage([datetime]$Day, $Buckets) {
	$afk = $Buckets | Where-Object { $_ -like 'aw-watcher-afk_*' } | Select-Object -First 1
	$win = $Buckets | Where-Object { $_ -like 'aw-watcher-window_*' } | Select-Object -First 1
	if (-not $afk -or -not $win) { return $null }
	$web = @($Buckets | Where-Object { $_ -like 'aw-watcher-web*' })
	$browserList = ($Browsers | ForEach-Object { '"' + $_ + '"' }) -join ', '

	$q = @(
		"afk = flood(query_bucket(""$afk""));",
		'not_afk = filter_keyvals(afk, "status", ["not-afk"]);',
		"win = flood(query_bucket(""$win""));",
		'win = filter_period_intersect(win, not_afk);',
		'apps = sort_by_duration(merge_events_by_keys(win, ["app"]));',
		'active = sum_durations(not_afk);'
	)
	if ($web.Count -gt 0) {
		$q += "browser = filter_keyvals(win, ""app"", [$browserList]);"
		$q += "web = flood(query_bucket(""$($web[0])""));"
		for ($i = 1; $i -lt $web.Count; $i++) { $q += "web = concat(web, flood(query_bucket(""$($web[$i])"")));" }
		$q += 'web = filter_period_intersect(web, browser);'
		$q += 'sites = sort_by_duration(merge_events_by_keys(split_url_events(web), ["$domain"]));'
		$q += 'RETURN = {"apps": apps, "sites": sites, "active": active};'
	} else {
		$q += 'RETURN = {"apps": apps, "active": active};'
	}

	$start = $Day.Date
	$period = '{0}/{1}' -f $start.ToString('yyyy-MM-ddTHH:mm:sszzz'), $start.AddDays(1).ToString('yyyy-MM-ddTHH:mm:sszzz')
	$body = @{ timeperiods = @($period); query = $q } | ConvertTo-Json -Depth 4 -Compress
	$result = @(Invoke-RestMethod -Method Post -Uri "$AwUrl/query/" -ContentType 'application/json' -Body $body -TimeoutSec 60 -UseBasicParsing)[0]

	$apps = @($result.apps | Where-Object { $_.data.app } | ForEach-Object { @{ name = $_.data.app; seconds = [double]$_.duration } })
	$sites = @($result.sites | Where-Object { $_.data.'$domain' } | ForEach-Object { @{ name = $_.data.'$domain'; seconds = [double]$_.duration } })
	return [ordered]@{
		date           = $start.ToString('yyyy-MM-dd')
		active_seconds = [double]$result.active
		apps           = $apps
		sites          = $sites
	}
}

function Send-Usage($Config, [string]$Email) {
	if (-not $Config.TrackUsage -or -not $Email) { return }
	try {
		$buckets = @((Invoke-RestMethod -Uri "$AwUrl/buckets/" -TimeoutSec 10 -UseBasicParsing).PSObject.Properties.Name)
	} catch {
		Write-Log "ActivityWatch not answering: $($_.Exception.Message)"
		Start-ActivityWatch
		return
	}
	$days = @()
	foreach ($back in 2, 1, 0) {   # re-send the last three days so an offline day catches up
		try {
			$day = Get-DayUsage (Get-Date).AddDays(-$back) $buckets
			if ($day) { $day.email = $Email; $day.device = $env:COMPUTERNAME; $days += $day }
		} catch { Write-Log "ActivityWatch query failed: $($_.Exception.Message)" }
	}
	if ($days.Count -eq 0) { return }
	[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
	$uri = $Config.Server.TrimEnd('/') + '/api/method/ictasyst_lk.hr.timeclock_api.log_usage'
	$headers = @{ Authorization = "token $($Config.ApiKey):$($Config.ApiSecret)" }
	$json = @{ days = $days } | ConvertTo-Json -Depth 6 -Compress
	try {
		$reply = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -ContentType 'application/json' `
			-Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 60 -UseBasicParsing
		Write-Log ("usage sent for {0} day(s), stored {1}" -f $days.Count, $reply.message.stored)
	} catch {
		Write-Log "usage send failed, will retry: $($_.Exception.Message)"
	}
}

function Test-SessionLocked {
	# The lock / sign-in screen (LogonUI) runs in the user's own session while it is locked.
	$session = (Get-Process -Id $PID).SessionId
	return [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
}

function Start-Watch($Config) {
	$single = New-Object Threading.Mutex($false, "Local\ICTAsystTimeclockWatch")
	if (-not $single.WaitOne(0)) { return }  # already watching this session

	$sid = Get-MySid
	$email = Resolve-MyEmail $Config
	if ($email) { [IO.File]::WriteAllText((Join-Path $UsersDir "$sid.txt"), $email) }
	Add-QueuedEvent 'logon' $email (Get-Date)
	try { Send-Queue $Config } catch { Write-Log "send error: $($_.Exception.Message)" }

	if ($Config.TrackUsage) { Start-ActivityWatch }
	$lastUsage = (Get-Date).AddMinutes(-28)   # first usage upload about 2 minutes after sign-in

	$idleLimit = [int]$Config.IdleMinutes * 60 * 1000
	$state = 'active'   # active | idle | locked
	$lastFlush = Get-Date
	while ($true) {
		Start-Sleep -Seconds 15
		try {
			$locked = Test-SessionLocked
			$idleMs = [TimeclockIdle]::IdleMilliseconds()
			$now = Get-Date
			if ($locked -and $state -ne 'locked') {
				# Started the break at the last input if it was idle first, else now.
				if ($state -eq 'active') { Add-QueuedEvent 'lock' $email $now.AddMilliseconds(-[Math]::Min($idleMs, 15000)) }
				$state = 'locked'
			} elseif (-not $locked -and $state -eq 'locked') {
				Add-QueuedEvent 'unlock' $email $now
				$state = 'active'
			} elseif ($state -eq 'active' -and $idleMs -ge $idleLimit) {
				Add-QueuedEvent 'idle' $email $now.AddMilliseconds(-$idleMs)
				$state = 'idle'
			} elseif ($state -eq 'idle' -and $idleMs -lt 60000) {
				Add-QueuedEvent 'active' $email $now.AddMilliseconds(-$idleMs)
				$state = 'active'
			}
			$queued = @(Get-ChildItem $QueueDir -Filter '*.json' -ErrorAction SilentlyContinue).Count
			if ($queued -gt 0 -and ($now - $lastFlush).TotalSeconds -ge 60) {
				Send-Queue $Config
				$lastFlush = $now
			}
			if (($now - $lastUsage).TotalMinutes -ge 30) {
				$lastUsage = $now
				Send-Usage $Config $email
			}
		} catch {
			Write-Log "watch error: $($_.Exception.Message)"
		}
	}
}

try {
	$config = Get-Config
	if ($Watch) {
		Start-Watch $config
	} elseif ($Event) {
		if ($UserSid) {
			# Running as SYSTEM for a sign-out: use the e-mail the user's own watcher saved.
			$map = Join-Path $UsersDir "$UserSid.txt"
			$email = if (Test-Path $map) { (Get-Content $map -Raw).Trim() } else { $null }
		} else {
			$email = Resolve-MyEmail $config
		}
		Add-QueuedEvent $Event $email (Get-Date)
		Send-Queue $config
	} elseif ($Flush) {
		Send-Queue $config
	}
} catch {
	Write-Log "error: $($_.Exception.Message)"
	exit 1
}
