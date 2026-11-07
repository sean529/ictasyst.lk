<#
.SYNOPSIS
  ICT Asyst LK timeclock agent for staff working on their own Windows PCs.

.DESCRIPTION
  A tray icon with Clock in / Clock out. Nothing is tracked while clocked out.

  While clocked in it sends these times to Frappe HR as Employee Checkins:
    clock in / clock out, lock / unlock, idle (no mouse or keyboard for IdleMinutes,
    default 5) / active again. Idle and locked time count as breaks.
  After AutoClockOutMinutes away (default 60) it clocks the person out at the time they left.

  When TrackUsage is on it also sends daily totals from ActivityWatch (open source, runs on
  the PC), counted only inside clocked-in time: minutes per app (e.g. EXCEL.EXE) and per
  website domain (e.g. docs.google.com). Window titles and full web addresses stay on the PC.
  No keystrokes or screenshots are recorded.

  -Watch          the tray app, started for the PC owner's account at sign-in.
  -Event logoff   sent by the SYSTEM task when Windows logs a sign-out (Winlogon 7002).
  -Flush          sends anything still queued.

  Events are queued as files and sent in batches, so nothing is lost when the PC is
  offline; the original times are kept.
#>
[CmdletBinding()]
param(
	[switch]$Watch,
	[ValidateSet('clockin', 'clockout', 'logoff', 'lock', 'unlock', 'idle', 'active', 'shutdown')]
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
	$defaults = @{ IdleMinutes = 5; AutoClockOutMinutes = 60; TrackUsage = $false; Mode = 'manual'; Email = ''; WindowsUser = '' }
	foreach ($k in $defaults.Keys) {
		if ($null -eq $config.$k -or $config.$k -eq '') { $config | Add-Member $k $defaults[$k] -Force }
	}
	return $config
}

function Get-MySid { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

function Test-IsOwner($Config) {
	# On a personal PC only the staff member's own Windows account is tracked.
	if (-not $Config.WindowsUser) { return $true }
	$me = "$env:USERDOMAIN\$env:USERNAME"
	return ($Config.WindowsUser -ieq $me) -or ($Config.WindowsUser -ieq $env:USERNAME) -or
		($Config.WindowsUser.Split('\')[-1] -ieq $env:USERNAME)
}

function Resolve-MyEmail($Config) {
	# 1. explicit map in config ("DOMAIN\user" or "user" -> e-mail), for shared PCs
	$account = "$env:USERDOMAIN\$env:USERNAME"
	if ($Config.UserMap) {
		foreach ($key in @($account, $env:USERNAME)) {
			$hit = $Config.UserMap.PSObject.Properties[$key]
			if ($hit) { return $hit.Value.ToLower() }
		}
	}
	# 2. the e-mail given at install, for the PC owner's account
	if ($Config.Email -and (Test-IsOwner $Config)) { return $Config.Email.ToLower() }
	# 3. Entra ID / domain sign-in name (company PCs)
	try {
		$upn = (& whoami.exe /upn 2>$null | Out-String).Trim()
		if ($upn -match '^[^@\s]+@[^@\s]+$') { return $upn.ToLower() }
	} catch { }
	# 4. username@EmailDomain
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

# Clocked-in periods, kept per user so app and website time is only counted inside them.
$PeriodsFile = Join-Path $env:LOCALAPPDATA 'ICTAsyst\Timeclock\periods.json'

function Get-Periods {
	if (-not (Test-Path $PeriodsFile)) { return @() }
	try {
		$data = Get-Content $PeriodsFile -Raw | ConvertFrom-Json
		return @(foreach ($x in @($data)) {
			[pscustomobject]@{ start = [datetime]::Parse("$($x.start)"); end = [datetime]::Parse("$($x.end)") }
		})
	} catch { return @() }
}

function Save-Periods($Periods) {
	New-Item -ItemType Directory -Force -Path (Split-Path $PeriodsFile) | Out-Null
	$keep = @($Periods | Where-Object { $_.end -gt (Get-Date).AddDays(-7) } | ForEach-Object {
		@{ start = $_.start.ToString('o'); end = $_.end.ToString('o') }
	})
	ConvertTo-Json -InputObject $keep -Compress | Set-Content -Path $PeriodsFile -Encoding UTF8
}

function Get-UsageQuery($Buckets) {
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
	return $q
}

function Get-DayUsage([datetime]$Day, $Query, $Periods) {
	# Each clocked-in period that falls on this day becomes one ActivityWatch time period.
	$dayStart = $Day.Date; $dayEnd = $dayStart.AddDays(1)
	$spans = @()
	foreach ($p in $Periods) {
		$a = if ($p.start -gt $dayStart) { $p.start } else { $dayStart }
		$b = if ($p.end -lt $dayEnd) { $p.end } else { $dayEnd }
		if ($b -gt $a) { $spans += '{0}/{1}' -f $a.ToString('yyyy-MM-ddTHH:mm:sszzz'), $b.ToString('yyyy-MM-ddTHH:mm:sszzz') }
	}
	if ($spans.Count -eq 0) { return $null }
	$body = @{ timeperiods = $spans; query = $Query } | ConvertTo-Json -Depth 4 -Compress
	$results = @(Invoke-RestMethod -Method Post -Uri "$AwUrl/query/" -ContentType 'application/json' -Body $body -TimeoutSec 60 -UseBasicParsing)

	$apps = @{}; $sites = @{}; $active = 0.0
	foreach ($r in $results) {
		$active += [double]$r.active
		foreach ($e in @($r.apps)) { if ($e.data.app) { $apps[$e.data.app] = [double]$apps[$e.data.app] + [double]$e.duration } }
		foreach ($e in @($r.sites)) { $d = $e.data.'$domain'; if ($d) { $sites[$d] = [double]$sites[$d] + [double]$e.duration } }
	}
	return [ordered]@{
		date           = $dayStart.ToString('yyyy-MM-dd')
		active_seconds = $active
		apps           = @($apps.Keys | ForEach-Object { @{ name = $_; seconds = $apps[$_] } })
		sites          = @($sites.Keys | ForEach-Object { @{ name = $_; seconds = $sites[$_] } })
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
	$query = Get-UsageQuery $buckets
	if (-not $query) { return }
	$periods = Get-Periods
	$days = @()
	foreach ($back in 2, 1, 0) {   # re-send the last three days so an offline day catches up
		try {
			$day = Get-DayUsage (Get-Date).AddDays(-$back) $query $periods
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

# ---- Tray app ----

$script:NoticeText = @"
While you are clocked in, this records:
 - clock in / clock out, lock / unlock
 - breaks: $('{0}')+ minutes without mouse or keyboard use
 - minutes per program and per website (site name only), from ActivityWatch

Nothing is recorded while you are clocked out.
Not recorded: what you type, your screen, window titles, full web addresses, files.
ActivityWatch keeps its detail on this PC only; open it from this menu to see it.
"@

function New-DotIcon([Drawing.Color]$Color) {
	$bmp = New-Object Drawing.Bitmap 16, 16
	$g = [Drawing.Graphics]::FromImage($bmp)
	$g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
	$g.Clear([Drawing.Color]::Transparent)
	$g.FillEllipse((New-Object Drawing.SolidBrush $Color), 1, 1, 14, 14)
	$g.Dispose()
	return [Drawing.Icon]::FromHandle($bmp.GetHicon())
}

function Update-Tray {
	$today = (Get-Date).Date
	$mins = 0
	foreach ($p in $script:Periods) {
		$a = if ($p.start -gt $today) { $p.start } else { $today }
		if ($p.end -gt $a) { $mins += ($p.end - $a).TotalMinutes }
	}
	$total = '{0}h {1:00}m clocked in today' -f [int][Math]::Floor($mins / 60), [int]($mins % 60)
	if ($script:ClockedIn) {
		$script:Tray.Icon = $script:IconIn
		$script:ItemClock.Text = 'Clock out'
		$away = if ($script:State -ne 'active') { ' (on a break)' } else { '' }
		$script:ItemStatus.Text = 'Clocked in since {0:HH:mm}{1}' -f $script:Current.start, $away
	} else {
		$script:Tray.Icon = $script:IconOut
		$script:ItemClock.Text = 'Clock in'
		$script:ItemStatus.Text = 'Clocked out: nothing is being recorded'
	}
	$script:ItemToday.Text = $total
	$text = "ICT Asyst timeclock: " + $(if ($script:ClockedIn) { 'clocked in' } else { 'clocked out' })
	$script:Tray.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
}

function Invoke-ClockIn {
	if ($script:ClockedIn) { return }
	$now = Get-Date
	$script:ClockedIn = $true
	$script:State = 'active'
	$script:Current = [pscustomobject]@{ start = $now; end = $now }
	$script:Periods = @($script:Periods) + $script:Current
	Save-Periods $script:Periods
	Add-QueuedEvent 'clockin' $script:Email $now
	if ($script:Config.TrackUsage) { Start-ActivityWatch }
	Update-Tray
}

function Invoke-ClockOut([datetime]$When, [string]$Message) {
	if (-not $script:ClockedIn) { return }
	$script:ClockedIn = $false
	$script:Current.end = $When
	Save-Periods $script:Periods
	Add-QueuedEvent 'clockout' $script:Email $When
	$script:State = 'active'
	Update-Tray
	if ($Message) { $script:Tray.ShowBalloonTip(10000, 'ICT Asyst timeclock', $Message, 'Info') }
}

function Invoke-Tick {
	try {
		$cfg = $script:Config
		$now = Get-Date
		$idleMs = [TimeclockIdle]::IdleMilliseconds()
		$locked = Test-SessionLocked
		if ($script:ClockedIn) {
			$script:Current.end = $now
			if ($locked -and $script:State -ne 'locked') {
				$at = $now.AddMilliseconds(-[Math]::Min($idleMs, 15000))
				if ($script:State -eq 'active') { Add-QueuedEvent 'lock' $script:Email $at; $script:AwaySince = $at }
				$script:State = 'locked'
			} elseif (-not $locked -and $script:State -eq 'locked') {
				Add-QueuedEvent 'unlock' $script:Email $now
				$script:State = 'active'
			} elseif ($script:State -eq 'active' -and $idleMs -ge ([int]$cfg.IdleMinutes * 60000)) {
				$script:AwaySince = $now.AddMilliseconds(-$idleMs)
				Add-QueuedEvent 'idle' $script:Email $script:AwaySince
				$script:State = 'idle'
			} elseif ($script:State -eq 'idle' -and $idleMs -lt 60000) {
				Add-QueuedEvent 'active' $script:Email $now.AddMilliseconds(-$idleMs)
				$script:State = 'active'
			}
			if ($script:State -ne 'active' -and [int]$cfg.AutoClockOutMinutes -gt 0 -and
				($now - $script:AwaySince).TotalMinutes -ge [int]$cfg.AutoClockOutMinutes) {
				Invoke-ClockOut $script:AwaySince ('You were clocked out at {0:HH:mm} after {1} minutes away. Clock in again when you start work.' -f $script:AwaySince, $cfg.AutoClockOutMinutes)
			}
			if (($now - $script:LastSave).TotalMinutes -ge 1) { Save-Periods $script:Periods; $script:LastSave = $now }
		} elseif ($cfg.Mode -eq 'auto' -and -not $locked -and $idleMs -lt 60000) {
			Invoke-ClockIn
		}
		Update-Tray
		$queued = @(Get-ChildItem $QueueDir -Filter '*.json' -ErrorAction SilentlyContinue).Count
		if ($queued -gt 0 -and ($now - $script:LastFlush).TotalSeconds -ge 60) {
			$script:LastFlush = $now
			Send-Queue $cfg
		}
		if (($now - $script:LastUsage).TotalMinutes -ge 30) {
			$script:LastUsage = $now
			Send-Usage $cfg $script:Email
		}
	} catch {
		Write-Log "tick error: $($_.Exception.Message)"
	}
}

function Start-Watch($Config) {
	if (-not (Test-IsOwner $Config)) { return }   # someone else's account on this PC
	$single = New-Object Threading.Mutex($false, "Local\ICTAsystTimeclockWatch")
	if (-not $single.WaitOne(0)) { return }       # already running in this session

	Add-Type -AssemblyName System.Windows.Forms, System.Drawing
	$script:Config = $Config
	$script:Email = Resolve-MyEmail $Config
	if (-not $script:Email) { Write-Log "no e-mail for $env:USERNAME; not starting"; return }
	[IO.File]::WriteAllText((Join-Path $UsersDir "$(Get-MySid).txt"), $script:Email)

	# A period left open by a crash or power cut ends where it was last saved.
	$script:Periods = @(Get-Periods)
	$script:ClockedIn = $false
	$script:State = 'active'
	$script:AwaySince = Get-Date
	$script:LastSave = Get-Date
	$script:LastFlush = (Get-Date).AddMinutes(-5)
	$script:LastUsage = (Get-Date).AddMinutes(-28)   # first usage upload about 2 minutes after sign-in

	$script:IconIn = New-DotIcon ([Drawing.Color]::FromArgb(46, 160, 67))
	$script:IconOut = New-DotIcon ([Drawing.Color]::FromArgb(140, 140, 140))
	$script:Tray = New-Object Windows.Forms.NotifyIcon
	$menu = New-Object Windows.Forms.ContextMenuStrip
	$script:ItemStatus = $menu.Items.Add('')
	$script:ItemStatus.Enabled = $false
	$script:ItemToday = $menu.Items.Add('')
	$script:ItemToday.Enabled = $false
	[void]$menu.Items.Add('-')
	$script:ItemClock = $menu.Items.Add('Clock in')
	$script:ItemClock.Font = New-Object Drawing.Font($script:ItemClock.Font, [Drawing.FontStyle]::Bold)
	$script:ItemClock.add_Click({ if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null } else { Invoke-ClockIn } })
	if ($Config.TrackUsage) {
		$menu.Items.Add('See my activity (ActivityWatch)').add_Click({ Start-Process 'http://localhost:5600' })
	}
	$menu.Items.Add('What is recorded').add_Click({
		[void][Windows.Forms.MessageBox]::Show(($script:NoticeText -f $script:Config.IdleMinutes), 'ICT Asyst timeclock')
	})
	$script:Tray.ContextMenuStrip = $menu
	$script:Tray.add_DoubleClick({ if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null } else { Invoke-ClockIn } })
	$script:Tray.Visible = $true
	Update-Tray

	if ($Config.Mode -eq 'auto') { Invoke-ClockIn }
	else { $script:Tray.ShowBalloonTip(10000, 'ICT Asyst timeclock', 'Clocked out. Click the dot and choose Clock in when you start work.', 'Info') }

	$timer = New-Object Windows.Forms.Timer
	$timer.Interval = 15000
	$timer.add_Tick({ Invoke-Tick })
	$timer.Start()
	[Windows.Forms.Application]::Run()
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
