<#
.SYNOPSIS
  ICT Asyst Agent for staff working on their own Windows PCs (clock in / out, breaks, app time).
  Up to 1.1.0 its files, tasks and folders were named 'Timeclock'; 1.2.0 moves them to 'Agent'
  and carries the sign-in and any open clock-in across.

.DESCRIPTION
  A tray icon. The person signs in once with their work Microsoft account, then uses
  Clock in / Clock out. Nothing is tracked while clocked out or signed out.

  While clocked in it sends these times to Frappe HR as Employee Checkins:
    clock in / clock out, lock / unlock, idle (no mouse or keyboard for IdleMinutes,
    default 5) / active again. Idle and locked time count as breaks.
  After AutoClockOutMinutes away (default 60) it clocks the person out at the time they left.

  When TrackUsage is on it also sends daily totals from ActivityWatch (open source, runs on
  the PC), counted only inside clocked-in time: minutes per app (e.g. EXCEL.EXE) and per
  website domain (e.g. docs.google.com). Window titles and full web addresses stay on the PC.
  No keystrokes or screenshots are recorded.

  -Watch    the tray app, started at sign-in for each Windows account.
  -Update   run as SYSTEM by the "Agent update" task: installs a newer published release.

  Check-ins are queued per user and sent in batches, so nothing is lost offline.
#>
[CmdletBinding()]
param(
	[switch]$Watch,
	[switch]$Update
)

$ErrorActionPreference = 'Stop'
$AppDir = $PSScriptRoot
$Root = Join-Path $env:ProgramData 'ICTAsyst\Agent'
$IsSystem = ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18')
$UserDir = if ($IsSystem) { $Root } else { Join-Path $env:LOCALAPPDATA 'ICTAsyst\Agent' }
$QueueDir = Join-Path $UserDir 'queue'
$LogFile = Join-Path $UserDir $(if ($IsSystem) { 'update.log' } else { 'agent.log' })
$PeriodsFile = Join-Path $UserDir 'periods.json'
$DeviceFile = Join-Path $UserDir 'device.bin'
# 1.2.0 renamed the folders from Timeclock to Agent: bring over this person's sign-in, queued
# check-ins and clock-in periods (DPAPI data is tied to the Windows account, not the path).
$OldUserDir = if ($IsSystem) { Join-Path $env:ProgramData 'ICTAsyst\Timeclock' } else { Join-Path $env:LOCALAPPDATA 'ICTAsyst\Timeclock' }
if (-not $IsSystem -and (Test-Path $OldUserDir) -and -not (Test-Path (Join-Path $UserDir 'device.bin'))) {
	try {
		New-Item -ItemType Directory -Force -Path $UserDir | Out-Null
		Get-ChildItem $OldUserDir -Force | Where-Object Name -ne 'timeclock.log' |
			ForEach-Object { Move-Item $_.FullName (Join-Path $UserDir $_.Name) -Force }
		Remove-Item $OldUserDir -Recurse -Force -ErrorAction SilentlyContinue
	} catch { }
}
foreach ($d in @($UserDir, $QueueDir)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null } }

function Get-AgentVersion {
	$f = Join-Path $AppDir 'version.txt'
	if (Test-Path $f) { return (Get-Content $f -Raw).Trim() }
	return '0.0.0'
}
$AgentVersion = Get-AgentVersion

function Write-Log([string]$Message) {
	try {
		$line = '{0:u} [{1} {2}] {3}' -f (Get-Date).ToUniversalTime(), $env:USERNAME, $AgentVersion, $Message
		Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
		$item = Get-Item $LogFile -ErrorAction SilentlyContinue
		if ($item -and $item.Length -gt 1MB) { Move-Item $LogFile "$LogFile.old" -Force -ErrorAction SilentlyContinue }
	} catch { }
}

function Get-Config {
	$config = Get-Content (Join-Path $Root 'config.json') -Raw | ConvertFrom-Json
	$defaults = @{ IdleMinutes = 5; AutoClockOutMinutes = 60; TrackUsage = $false; Mode = 'manual'; SignerThumbprint = '' }
	foreach ($k in $defaults.Keys) {
		if ($null -eq $config.$k -or $config.$k -eq '') { $config | Add-Member $k $defaults[$k] -Force }
	}
	return $config
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Get-ApiUrl($Config, [string]$Method) {
	return $Config.Server.TrimEnd('/') + '/api/method/' + $Method
}

# ---- Microsoft sign-in and the PC's device key ----

Add-Type -AssemblyName System.Security

function Get-Device {
	if (-not (Test-Path $DeviceFile)) { return $null }
	try {
		$bytes = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($DeviceFile), $null, 'CurrentUser')
		return [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
	} catch { return $null }
}

function Save-Device($Device) {
	$json = $Device | ConvertTo-Json -Compress
	$bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($json), $null, 'CurrentUser')
	[IO.File]::WriteAllBytes($DeviceFile, $bytes)
}

function Get-AuthHeaders {
	$d = $script:Device
	if (-not $d) { return $null }
	return @{ 'X-LK-Device' = "$($d.device):$($d.secret)"; 'X-LK-Agent-Version' = $AgentVersion }
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
	return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-RandomBytes([int]$Count) {
	$b = New-Object byte[] $Count
	[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
	return , $b
}

function Get-QueryValue([string]$Query, [string]$Name) {
	foreach ($pair in $Query.TrimStart('?').Split('&')) {
		$k, $v = $pair.Split('=', 2)
		if ($k -eq $Name) { return [Uri]::UnescapeDataString(($v -replace '\+', ' ')) }
	}
	return $null
}

function Get-ServerMessage($ErrorRecord) {
	# Frappe puts the readable reason in _server_messages (a JSON list of JSON strings).
	$detail = $ErrorRecord.ErrorDetails.Message
	try {
		$outer = $detail | ConvertFrom-Json
		$msgs = @($outer._server_messages | ConvertFrom-Json) | ForEach-Object { ($_ | ConvertFrom-Json).message }
		if ($msgs) { return ($msgs -join ' ') }
		if ($outer.exception) { return $outer.exception }
	} catch { }
	return $detail
}

function Invoke-MicrosoftSignIn($Config) {
	# Authorization code with PKCE. The browser comes back to a one-off listener on this PC.
	$verifier = ConvertTo-Base64Url (Get-RandomBytes 48)
	$sha = [Security.Cryptography.SHA256]::Create()
	$challenge = ConvertTo-Base64Url ($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($verifier)))
	$state = ConvertTo-Base64Url (Get-RandomBytes 16)

	$listeners = @()
	$l4 = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
	$l4.Start()
	$listeners += $l4
	$port = ([Net.IPEndPoint]$l4.LocalEndpoint).Port
	try { $l6 = New-Object Net.Sockets.TcpListener([Net.IPAddress]::IPv6Loopback, $port); $l6.Start(); $listeners += $l6 } catch { }
	$redirect = "http://localhost:$port"

	$auth = "https://login.microsoftonline.com/$($Config.TenantId)/oauth2/v2.0/authorize?" + (@(
			"client_id=$($Config.ClientId)", 'response_type=code', "redirect_uri=$([Uri]::EscapeDataString($redirect))",
			'response_mode=query', 'scope=openid%20profile%20email', "code_challenge=$challenge",
			'code_challenge_method=S256', "state=$state", 'prompt=select_account'
		) -join '&')
	Start-Process $auth

	$code = $null; $err = $null
	$deadline = (Get-Date).AddMinutes(5)
	try {
		while (-not $code -and -not $err -and (Get-Date) -lt $deadline) {
			$ready = $listeners | Where-Object { $_.Pending() } | Select-Object -First 1
			if (-not $ready) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 200; continue }
			$client = $ready.AcceptTcpClient()
			try {
				$stream = $client.GetStream()
				$stream.ReadTimeout = 5000
				$reader = New-Object IO.StreamReader($stream)
				$first = $reader.ReadLine()
				if ($first -notmatch '^GET (\S+) HTTP') { continue }
				$path = $Matches[1]
				$query = if ($path.Contains('?')) { $path.Substring($path.IndexOf('?')) } else { '' }
				if (-not $query) { continue }   # e.g. favicon
				if ((Get-QueryValue $query 'state') -ne $state) { $err = 'Sign-in did not match. Try again.' }
				elseif (Get-QueryValue $query 'error') { $err = Get-QueryValue $query 'error_description' }
				else { $code = Get-QueryValue $query 'code' }
				$msg = if ($code) { 'Signed in. You can close this tab and go back to the ICT Asyst Agent.' } else { "Sign-in failed: $err" }
				$html = "<html><body style='font-family:Segoe UI,sans-serif;padding:40px'><h2>ICT Asyst Agent</h2><p>$([Security.SecurityElement]::Escape($msg))</p></body></html>"
				$body = [Text.Encoding]::UTF8.GetBytes($html)
				$head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
				$stream.Write($head, 0, $head.Length); $stream.Write($body, 0, $body.Length); $stream.Flush()
			} finally { $client.Close() }
		}
	} finally { $listeners | ForEach-Object { try { $_.Stop() } catch { } } }
	if ($err) { throw $err }
	if (-not $code) { throw 'Sign-in timed out. Try again.' }

	$token = Invoke-RestMethod -Method Post -Uri "https://login.microsoftonline.com/$($Config.TenantId)/oauth2/v2.0/token" `
		-ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -Body @{
		client_id = $Config.ClientId; grant_type = 'authorization_code'; code = $code
		redirect_uri = $redirect; code_verifier = $verifier; scope = 'openid profile email'
	}
	if (-not $token.id_token) { throw 'Microsoft did not return a sign-in token.' }

	try {
		$reply = Invoke-RestMethod -Method Post -Uri (Get-ApiUrl $Config 'ictasyst_lk.hr.timeclock_auth.register_device') `
			-UseBasicParsing -TimeoutSec 60 -Body @{
			id_token = $token.id_token; device_name = $env:COMPUTERNAME; windows_user = "$env:USERDOMAIN\$env:USERNAME"
		}
	} catch {
		throw "The HR system refused the sign-in. $(Get-ServerMessage $_)"
	}
	$d = $reply.message
	$device = [pscustomobject]@{ device = $d.device; secret = $d.secret; email = $d.email; name = $d.employee_name }
	Save-Device $device
	Write-Log "signed in as $($d.email) (device $($d.device))"
	return $device
}

function Invoke-SignedOut([string]$Why) {
	# The server refused the device key (disabled by HR, or removed).
	Write-Log "signed out: $Why"
	Remove-Item $DeviceFile -Force -ErrorAction SilentlyContinue
	if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null }
	$script:Device = $null
	if ($script:Tray) {
		Update-Tray
		$script:Tray.ShowBalloonTip(10000, 'ICT Asyst Agent', 'You are signed out of the ICT Asyst Agent. Sign in again from the tray icon.', 'Warning')
	}
}

function Test-AuthError($ErrorRecord) {
	$r = $ErrorRecord.Exception.Response
	return ($r -and ([int]$r.StatusCode -eq 401 -or [int]$r.StatusCode -eq 403))
}

# ---- check-in queue ----

function Add-QueuedEvent([string]$Name, [datetime]$When) {
	$body = [ordered]@{
		event  = $Name
		time   = $When.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
		device = $env:COMPUTERNAME
	} | ConvertTo-Json -Compress
	$file = Join-Path $QueueDir ('{0:D19}-{1}.json' -f $When.ToUniversalTime().Ticks, [guid]::NewGuid().ToString('N'))
	[IO.File]::WriteAllText($file, $body)
	Write-Log "queued $Name"
}

function Send-Queue($Config, [int]$Timeout = 30) {
	$headers = Get-AuthHeaders
	if (-not $headers) { return }
	$uri = Get-ApiUrl $Config 'ictasyst_lk.hr.timeclock_api.log_events'
	while ($true) {
		$files = @(Get-ChildItem $QueueDir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 200)
		if ($files.Count -eq 0) { return }
		$events = @(); $sent = @()
		foreach ($f in $files) {
			try { $events += (Get-Content $f.FullName -Raw | ConvertFrom-Json); $sent += $f }
			catch { Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue }
		}
		if ($events.Count -eq 0) { continue }
		$json = @{ events = $events } | ConvertTo-Json -Depth 4 -Compress
		try {
			$reply = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -ContentType 'application/json' `
				-Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $Timeout -UseBasicParsing
		} catch {
			if (Test-AuthError $_) { Invoke-SignedOut "device key refused: $(Get-ServerMessage $_)"; return }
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
}

Add-Type -ErrorAction SilentlyContinue -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AgentIdle {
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

function Test-SessionLocked {
	# The lock / sign-in screen (LogonUI) runs in the user's own session while it is locked.
	$session = (Get-Process -Id $PID).SessionId
	return [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
}

# ---- clocked-in periods (so app and website time is only counted inside them) ----

function Get-Periods {
	if (-not (Test-Path $PeriodsFile)) { return @() }
	try {
		$data = Get-Content $PeriodsFile -Raw | ConvertFrom-Json
		return @(foreach ($x in @($data)) {
			[pscustomobject]@{ start = [datetime]::Parse("$($x.start)"); end = [datetime]::Parse("$($x.end)"); open = [bool]$x.open }
		})
	} catch { return @() }
}

function Save-Periods($Periods) {
	$keep = @($Periods | Where-Object { $_.end -gt (Get-Date).AddDays(-7) } | ForEach-Object {
		@{ start = $_.start.ToString('o'); end = $_.end.ToString('o'); open = [bool]$_.open }
	})
	ConvertTo-Json -InputObject $keep -Compress | Set-Content -Path $PeriodsFile -Encoding UTF8
}

# ---- app and website totals from ActivityWatch ----

$AwUrl = 'http://localhost:5600/api/0'
$Browsers = @('chrome.exe', 'msedge.exe', 'firefox.exe', 'brave.exe', 'opera.exe', 'vivaldi.exe',
	'Chrome.exe', 'MSEdge.exe', 'Firefox.exe')

function Start-ActivityWatch {
	$session = (Get-Process -Id $PID).SessionId
	if (Get-Process -Name aw-qt -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }) { return }
	$exe = @(
		"$env:ProgramFiles\ActivityWatch\aw-qt.exe",
		"${env:ProgramFiles(x86)}\ActivityWatch\aw-qt.exe",
		"$env:LOCALAPPDATA\Programs\ActivityWatch\aw-qt.exe"
	) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
	if ($exe) { Start-Process -FilePath $exe; Write-Log 'started ActivityWatch' }
	else { Write-Log 'ActivityWatch not installed' }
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
		foreach ($e in @($r.sites)) { $dom = $e.data.'$domain'; if ($dom) { $sites[$dom] = [double]$sites[$dom] + [double]$e.duration } }
	}
	return [ordered]@{
		date           = $dayStart.ToString('yyyy-MM-dd')
		device         = $env:COMPUTERNAME
		active_seconds = $active
		apps           = @($apps.Keys | ForEach-Object { @{ name = $_; seconds = $apps[$_] } })
		sites          = @($sites.Keys | ForEach-Object { @{ name = $_; seconds = $sites[$_] } })
	}
}

function Send-Usage($Config) {
	$headers = Get-AuthHeaders
	if (-not $Config.TrackUsage -or -not $headers) { return }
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
			if ($day) { $days += $day }
		} catch { Write-Log "ActivityWatch query failed: $($_.Exception.Message)" }
	}
	if ($days.Count -eq 0) { return }
	$json = @{ days = $days } | ConvertTo-Json -Depth 6 -Compress
	try {
		$reply = Invoke-RestMethod -Method Post -Uri (Get-ApiUrl $Config 'ictasyst_lk.hr.timeclock_api.log_usage') -Headers $headers `
			-ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 60 -UseBasicParsing
		Write-Log ("usage sent for {0} day(s), stored {1}" -f $days.Count, $reply.message.stored)
	} catch {
		if (Test-AuthError $_) { Invoke-SignedOut "device key refused: $(Get-ServerMessage $_)"; return }
		Write-Log "usage send failed, will retry: $($_.Exception.Message)"
	}
}

# ---- self-update (SYSTEM) ----

function Invoke-Update($Config) {
	$uri = (Get-ApiUrl $Config 'ictasyst_lk.hr.timeclock_api.latest_release') + "?current=$AgentVersion"
	$release = (Invoke-RestMethod -Uri $uri -TimeoutSec 30 -UseBasicParsing).message
	if (-not $release -or -not $release.version) { return }
	if ([version]$release.version -le [version]$AgentVersion) { return }

	# Only download from our own server.
	if (([Uri]$release.url).Host -ne ([Uri]$Config.Server).Host) { throw "release URL is not on $($Config.Server)" }
	$dir = Join-Path $Root 'update'
	New-Item -ItemType Directory -Force -Path $dir | Out-Null
	& icacls.exe $dir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
	$file = Join-Path $dir "ICTAsyst-Agent-Setup-$($release.version).exe"
	Write-Log "downloading $($release.version)"
	Invoke-WebRequest -Uri $release.url -OutFile $file -UseBasicParsing -TimeoutSec 600
	$hash = (Get-FileHash $file -Algorithm SHA256).Hash.ToLower()
	if ($hash -ne ([string]$release.sha256).ToLower()) { Remove-Item $file -Force; throw 'download does not match its SHA-256; not installed' }
	if ($Config.SignerThumbprint) {
		$sig = Get-AuthenticodeSignature $file
		if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ne $Config.SignerThumbprint) {
			Remove-Item $file -Force; throw "installer is not signed by $($Config.SignerThumbprint); not installed"
		}
	}
	Write-Log "installing $($release.version)"
	$p = Start-Process -FilePath $file -ArgumentList '/S' -Wait -PassThru
	Write-Log "installer exit code $($p.ExitCode)"
	Remove-Item $file -Force -ErrorAction SilentlyContinue
}

function Remove-OldTimeclock {
	# 1.1.0 and older lived in ...\ICTAsyst\Timeclock. The 1.2.0 setup leaves a small hand-over script
	# there for a tray app that was running; tidy it away once nothing runs from it.
	$oldApp = Join-Path (Split-Path $AppDir -Parent) 'Timeclock'
	$oldData = Join-Path $env:ProgramData 'ICTAsyst\Timeclock'
	if (-not (Test-Path $oldApp) -and -not (Test-Path $oldData)) { return }
	$busy = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
		Where-Object { $_.CommandLine -like '*\Timeclock\Timeclock.ps1*' }
	if ($busy) { return }
	foreach ($d in $oldApp, $oldData) { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
	Write-Log 'removed the old Timeclock folders'
}

# ---- tray app ----

$script:NoticeText = @"
While you are clocked in, this records:
 - clock in / clock out, lock / unlock
 - breaks: {0}+ minutes without mouse or keyboard use
 - minutes per program and per website (site name only), from ActivityWatch

Nothing is recorded while you are clocked out.
Not recorded: what you type, your screen, window titles, full web addresses, files.
ActivityWatch keeps its detail on this PC only; open it from this menu to see it.

Agent version {1}
"@

function New-TrayIcon([Drawing.Color]$Color) {
	# The ICT Asyst logo with a status dot (green = clocked in, grey = not) in the corner.
	$size = [Windows.Forms.SystemInformation]::SmallIconSize.Width
	if ($size -lt 16) { $size = 16 }
	$bmp = New-Object Drawing.Bitmap $size, $size
	$g = [Drawing.Graphics]::FromImage($bmp)
	$g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
	$g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
	$g.Clear([Drawing.Color]::Transparent)
	$ico = Join-Path $AppDir 'agent.ico'
	if (Test-Path $ico) {
		$logo = New-Object Drawing.Icon($ico, $size, $size)
		$g.DrawIcon($logo, (New-Object Drawing.Rectangle 0, 0, $size, $size))
		$logo.Dispose()
		$d = [int][Math]::Round($size * 0.55)
		$x = $size - $d
		$g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::White)), $x - 1, $x - 1, $d + 1, $d + 1)
		$g.FillEllipse((New-Object Drawing.SolidBrush $Color), $x, $x, $d - 1, $d - 1)
	} else {
		$g.FillEllipse((New-Object Drawing.SolidBrush $Color), 1, 1, $size - 2, $size - 2)
	}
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
	$signedIn = [bool]$script:Device
	$script:ItemSignIn.Visible = -not $signedIn
	$script:ItemSignOut.Visible = $signedIn
	$script:ItemClock.Enabled = $signedIn
	if (-not $signedIn) {
		$script:Tray.Icon = $script:IconOut
		$script:ItemClock.Text = 'Clock in'
		$script:ItemStatus.Text = 'Not signed in: nothing is being recorded'
	} elseif ($script:ClockedIn) {
		$script:Tray.Icon = $script:IconIn
		$script:ItemClock.Text = 'Clock out'
		$away = if ($script:State -ne 'active') { ' (on a break)' } else { '' }
		$script:ItemStatus.Text = 'Clocked in since {0:HH:mm}{1}' -f $script:Current.start, $away
	} else {
		$script:Tray.Icon = $script:IconOut
		$script:ItemClock.Text = 'Clock in'
		$script:ItemStatus.Text = 'Clocked out: nothing is being recorded'
	}
	$script:ItemWho.Text = if ($signedIn) { "Signed in as $($script:Device.name) ($($script:Device.email))" } else { 'ICT Asyst Agent' }
	$script:ItemToday.Text = '{0}h {1:00}m clocked in today' -f [int][Math]::Floor($mins / 60), [int]($mins % 60)
	$text = 'ICT Asyst Agent: ' + $(if (-not $signedIn) { 'not signed in' } elseif ($script:ClockedIn) { 'clocked in' } else { 'clocked out' })
	$script:Tray.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
}

function Show-ClockInPrompt {
	# A small window at the bottom right when someone comes back to the PC while clocked out,
	# so they don't forget to clock in. "Not now" leaves it until they are next away.
	if ($script:Prompt -and -not $script:Prompt.IsDisposed) { return }
	$f = New-Object Windows.Forms.Form
	$f.Text = 'ICT Asyst Agent'
	$f.FormBorderStyle = 'FixedToolWindow'
	$f.StartPosition = 'Manual'
	$f.TopMost = $true
	$f.ShowInTaskbar = $false
	$f.ClientSize = New-Object Drawing.Size 300, 110
	$f.Font = New-Object Drawing.Font('Segoe UI', 9.5)
	$area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
	$f.Location = New-Object Drawing.Point ($area.Right - $f.Width - 12), ($area.Bottom - $f.Height - 12)
	$label = New-Object Windows.Forms.Label
	$label.Text = "Welcome back. You are clocked out.`nClock in now if you are starting work."
	$label.SetBounds(14, 12, 276, 44)
	$in = New-Object Windows.Forms.Button
	$in.Text = 'Clock in'
	$in.SetBounds(104, 66, 90, 30)
	$in.add_Click({ $script:Prompt.Close(); Invoke-ClockIn })
	$later = New-Object Windows.Forms.Button
	$later.Text = 'Not now'
	$later.SetBounds(200, 66, 90, 30)
	$later.add_Click({ $script:Prompt.Close() })
	$f.Controls.AddRange(@($label, $in, $later))
	$f.add_FormClosed({ $script:Prompt.Dispose(); $script:Prompt = $null })
	$script:Prompt = $f
	$f.Show()
	$f.Activate()
	Write-Log 'clock-in reminder shown'
}

function Close-ClockInPrompt {
	if ($script:Prompt -and -not $script:Prompt.IsDisposed) { $script:Prompt.Close() }
}

function Invoke-ClockIn {
	if ($script:ClockedIn -or -not $script:Device) { return }
	$now = Get-Date
	Close-ClockInPrompt
	$script:ClockedIn = $true
	$script:State = 'active'
	$script:Current = [pscustomobject]@{ start = $now; end = $now; open = $true }
	$script:Periods = @($script:Periods) + $script:Current
	Save-Periods $script:Periods
	Add-QueuedEvent 'clockin' $now
	$script:LastUsage = $now.AddMinutes(-($script:UsageMinutes - 2))   # first activity upload 2 minutes after clocking in
	if ($script:Config.TrackUsage) { Start-ActivityWatch }
	Update-Tray
}

function Invoke-ClockOut([datetime]$When, [string]$Message) {
	if (-not $script:ClockedIn) { return }
	$script:ClockedIn = $false
	$script:Current.end = $When
	$script:Current.open = $false
	Save-Periods $script:Periods
	Add-QueuedEvent 'clockout' $When
	$script:UsageDue = $true   # send the day's activity totals at the next tick
	$script:State = 'active'
	if ($script:Tray) { Update-Tray }
	if ($Message) { $script:Tray.ShowBalloonTip(10000, 'ICT Asyst Agent', $Message, 'Info') }
}

function Invoke-SignInClick {
	try {
		$script:Device = Invoke-MicrosoftSignIn $script:Config
		Update-Tray
		$script:Tray.ShowBalloonTip(10000, 'ICT Asyst Agent', "Signed in as $($script:Device.name). Choose Clock in when you start work.", 'Info')
	} catch {
		Write-Log "sign-in failed: $($_.Exception.Message)"
		[void][Windows.Forms.MessageBox]::Show("Sign-in did not work.`n`n$($_.Exception.Message)", 'ICT Asyst Agent')
	}
}

function Restart-Agent {
	# A newer version was installed: hand over to it, staying clocked in (the open period carries over).
	Write-Log "restarting for version $(Get-AgentVersion)"
	if ($script:Current -and $script:ClockedIn) { $script:Current.end = Get-Date; Save-Periods $script:Periods }
	$script:Timer.Stop()
	$script:Tray.Visible = $false
	$script:Single.ReleaseMutex()
	$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
	Start-Process -FilePath "$env:SystemRoot\System32\conhost.exe" -ArgumentList @(
		'--headless', "`"$ps`"", '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
		'-File', "`"$(Join-Path $AppDir 'Agent.ps1')`"", '-Watch')
	[Windows.Forms.Application]::Exit()
}

function Invoke-Tick {
	try {
		$cfg = $script:Config
		$now = Get-Date
		if ((Get-AgentVersion) -ne $AgentVersion) { Restart-Agent; return }
		$idleMs = [AgentIdle]::IdleMilliseconds()
		$locked = Test-SessionLocked
		if ($script:ClockedIn) {
			$script:Current.end = $now
			if ($locked -and $script:State -ne 'locked') {
				$at = $now.AddMilliseconds(-[Math]::Min($idleMs, 15000))
				if ($script:State -eq 'active') { Add-QueuedEvent 'lock' $at; $script:AwaySince = $at }
				$script:State = 'locked'
			} elseif (-not $locked -and $script:State -eq 'locked') {
				Add-QueuedEvent 'unlock' $now
				$script:State = 'active'
			} elseif ($script:State -eq 'active' -and $idleMs -ge ([int]$cfg.IdleMinutes * 60000)) {
				$script:AwaySince = $now.AddMilliseconds(-$idleMs)
				Add-QueuedEvent 'idle' $script:AwaySince
				$script:State = 'idle'
			} elseif ($script:State -eq 'idle' -and $idleMs -lt 60000) {
				Add-QueuedEvent 'active' $now.AddMilliseconds(-$idleMs)
				$script:State = 'active'
			}
			if ($script:State -ne 'active' -and [int]$cfg.AutoClockOutMinutes -gt 0 -and
				($now - $script:AwaySince).TotalMinutes -ge [int]$cfg.AutoClockOutMinutes) {
				Invoke-ClockOut $script:AwaySince ('You were clocked out at {0:HH:mm} after {1} minutes away. Clock in again when you start work.' -f $script:AwaySince, $cfg.AutoClockOutMinutes)
			}
			if (($now - $script:LastSave).TotalMinutes -ge 1) { Save-Periods $script:Periods; $script:LastSave = $now }
		} elseif ($cfg.Mode -eq 'auto' -and $script:Device -and -not $locked -and $idleMs -lt 60000) {
			Invoke-ClockIn
		} elseif ($script:Device) {
			# Clocked out: once they have been away (locked, or idle for IdleMinutes) and use the
			# mouse or keyboard again, ask them to clock in.
			if ($locked -or $idleMs -ge ([int]$cfg.IdleMinutes * 60000)) {
				$script:WasAway = $true
			} elseif ($script:WasAway -and $idleMs -lt 60000) {
				$script:WasAway = $false
				Show-ClockInPrompt
			}
		}
		Update-Tray
		$queued = @(Get-ChildItem $QueueDir -Filter '*.json' -ErrorAction SilentlyContinue).Count
		if ($queued -gt 0 -and ($now - $script:LastFlush).TotalSeconds -ge 60) {
			$script:LastFlush = $now
			Send-Queue $cfg
		}
		if ($script:UsageDue -or ($script:ClockedIn -and ($now - $script:LastUsage).TotalMinutes -ge $script:UsageMinutes)) {
			$script:LastUsage = $now
			$script:UsageDue = $false
			Send-Usage $cfg
		}
	} catch {
		Write-Log "tick error: $($_.Exception.Message)"
	}
}

function Start-Watch($Config) {
	# 1.1.0 and older used another lock name: wait for an old copy that is handing over to close.
	$old = New-Object Threading.Mutex($false, 'Local\ICTAsystTimeclockWatch')
	try { if ($old.WaitOne(10000)) { $old.ReleaseMutex() } } catch [Threading.AbandonedMutexException] { } catch { }
	$old.Dispose()
	$script:Single = New-Object Threading.Mutex($false, 'Local\ICTAsystAgentWatch')
	$got = $false
	for ($i = 0; $i -lt 20 -and -not $got; $i++) {   # wait a little if an older copy is handing over
		try { $got = $script:Single.WaitOne(500) } catch [Threading.AbandonedMutexException] { $got = $true }
	}
	if (-not $got) { return }

	Add-Type -AssemblyName System.Windows.Forms, System.Drawing
	$script:Config = $Config
	$script:Device = Get-Device
	$script:ClockedIn = $false
	$script:State = 'active'
	$script:AwaySince = Get-Date
	$script:LastSave = Get-Date
	$script:LastFlush = (Get-Date).AddMinutes(-5)
	# Activity totals go up every 10 minutes while clocked in, and once more after clocking out.
	$script:UsageMinutes = 10
	$script:LastUsage = Get-Date
	$script:UsageDue = $true   # catch up on earlier days at start
	$script:WasAway = $false   # set while clocked out and away; the next activity shows the clock-in reminder
	$script:Prompt = $null

	# A period left open: carry on if it was saved in the last 3 minutes (agent restart or update),
	# otherwise close it (sign-out, shut-down, power cut) and send the clock-out at its last saved time.
	$script:Periods = @(Get-Periods)
	foreach ($p in @($script:Periods | Where-Object { $_.open })) {
		if ($script:Device -and -not $script:ClockedIn -and ((Get-Date) - $p.end).TotalMinutes -le 3) {
			$script:ClockedIn = $true; $script:Current = $p
		} else {
			$p.open = $false
			Add-QueuedEvent 'clockout' $p.end
		}
	}
	Save-Periods $script:Periods

	$script:IconIn = New-TrayIcon ([Drawing.Color]::FromArgb(46, 160, 67))
	$script:IconOut = New-TrayIcon ([Drawing.Color]::FromArgb(140, 140, 140))
	$script:Tray = New-Object Windows.Forms.NotifyIcon
	$menu = New-Object Windows.Forms.ContextMenuStrip
	$script:ItemWho = $menu.Items.Add('')
	$script:ItemWho.Enabled = $false
	$script:ItemStatus = $menu.Items.Add('')
	$script:ItemStatus.Enabled = $false
	$script:ItemToday = $menu.Items.Add('')
	$script:ItemToday.Enabled = $false
	[void]$menu.Items.Add('-')
	$script:ItemClock = $menu.Items.Add('Clock in')
	$script:ItemClock.Font = New-Object Drawing.Font($script:ItemClock.Font, [Drawing.FontStyle]::Bold)
	$script:ItemClock.add_Click({ if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null } else { Invoke-ClockIn } })
	$script:ItemSignIn = $menu.Items.Add('Sign in with Microsoft...')
	$script:ItemSignIn.add_Click({ Invoke-SignInClick })
	[void]$menu.Items.Add('-')
	if ($Config.TrackUsage) {
		$menu.Items.Add('See my activity (ActivityWatch)').add_Click({ Start-Process 'http://localhost:5600' })
	}
	$menu.Items.Add('What is recorded').add_Click({
		[void][Windows.Forms.MessageBox]::Show(($script:NoticeText -f $script:Config.IdleMinutes, $AgentVersion), 'ICT Asyst Agent')
	})
	$script:ItemSignOut = $menu.Items.Add('Sign out of ICT Asyst Agent')
	$script:ItemSignOut.add_Click({
		if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null }
		Send-Queue $script:Config 15
		Remove-Item $DeviceFile -Force -ErrorAction SilentlyContinue
		$script:Device = $null
		Update-Tray
	})
	$script:Tray.ContextMenuStrip = $menu
	$script:Tray.add_DoubleClick({
		if (-not $script:Device) { Invoke-SignInClick }
		elseif ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null }
		else { Invoke-ClockIn }
	})
	$script:Tray.Visible = $true
	Update-Tray

	# Signing out of Windows or shutting down while clocked in: clock out now and try to send it.
	[Microsoft.Win32.SystemEvents]::add_SessionEnding({
		if ($script:ClockedIn) { Invoke-ClockOut (Get-Date) $null; try { Send-Queue $script:Config 5 } catch { } }
	})

	if (-not $script:Device) {
		$script:Tray.ShowBalloonTip(15000, 'ICT Asyst Agent', 'Sign in with your work Microsoft account: click the ICT Asyst icon in the tray, then "Sign in with Microsoft".', 'Info')
	} elseif ($script:ClockedIn) {
		Write-Log 'resumed clocked in after restart'
	} elseif ($Config.Mode -eq 'auto') {
		Invoke-ClockIn
	} else {
		Show-ClockInPrompt
	}

	$script:Timer = New-Object Windows.Forms.Timer
	$script:Timer.Interval = 15000
	$script:Timer.add_Tick({ Invoke-Tick })
	$script:Timer.Start()
	[Windows.Forms.Application]::Run()
	$script:Tray.Visible = $false
}

try {
	$config = Get-Config
	if ($Update) {
		Remove-OldTimeclock
		Invoke-Update $config
	} elseif ($Watch) {
		Start-Watch $config
	}
} catch {
	Write-Log "error: $($_.Exception.Message)"
	exit 1
}
