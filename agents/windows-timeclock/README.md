# Windows timeclock agent

For staff working on **their own Windows PCs**. A tray icon has **Clock in / Clock out**, and
**nothing is tracked while clocked out**. While clocked in:

1. **Working time:** clock in, clock out, lock, unlock, and breaks (no mouse or keyboard for
   **5 minutes**) go to Frappe HR at https://erp.ictasyst.lk as **Employee Checkins**. Breaks and
   idle time are not counted as work. Frappe HR's auto attendance turns these into attendance
   and hours worked (see *Hours and lunch* below).
2. **App and website time** (`-TrackUsage`): [ActivityWatch](https://activitywatch.net) (open source,
   MPL-2.0) runs on the PC. The agent sends **daily totals inside clocked-in time only** to
   **LK Daily Activity**: active minutes, minutes per app (e.g. `EXCEL.EXE`) and minutes per
   website domain (e.g. `docs.google.com`).

After **60 minutes** away (idle or locked), the agent clocks the person out at the time they left and
shows a message. Each sign-in starts clocked out.

What stays on the PC: window titles and full web addresses (ActivityWatch keeps them locally; the
person can open them from the tray menu). Nothing records keystrokes or screens. Only the staff
member's own Windows account is tracked; other accounts on the same PC are ignored.

## Why this and not an existing tool

Checked first (project rule):

- **ActivityWatch** (MPL-2.0, ~19k stars) records apps, window titles and browser tabs locally
  per PC, but has no central server and no clock in/out. Used here for app and website time: the
  agent asks the local ActivityWatch for totals inside clocked-in periods and sends only those.
- **Kimai / other timesheet apps** need staff to start and stop timers by hand and keep a second
  system next to Frappe HR.
- **Frappe HR Employee Checkin + Shift Type** already does attendance and working hours from IN/OUT
  logs, and is what biometric devices feed. So the agent only produces those logs. It is plain
  PowerShell (built into Windows), with no extra install or licence.

## Hours and lunch

`bench migrate` creates the Shift Type **Flexible 8 hours** (HR → Shift Type). All values can be edited there:

- any time of day (00:00 to 23:59), working hours = sum of clocked-in time minus breaks
- under **8 hours** = Half Day, under **4 hours** = Absent (*Working Hours Threshold* fields)
- **Unpaid lunch break (minutes)**: **60**. Breaks and idle time (5+ minutes) count towards it. If
  the day's breaks add up to less than this, the difference is taken off working hours.
  Example: clocked in 09:00 to 18:00 with 20 minutes of breaks, so 8h 40m worked, less the
  remaining 40 minutes of lunch, gives 8h 00m.
- auto attendance is on from the day of install

Set **Flexible 8 hours** as the **Default Shift** on each Employee (or use Shift Assignment).
Work that runs past midnight is counted on the day it happens.

## One-time set-up in ERPNext

1. `bench --site erp.ictasyst.lk migrate` after pulling this branch. It creates the role
   **LK Timeclock Agent**, the **LK Daily Activity** list and the **Flexible 8 hours** shift.
2. Create a user `timeclock@ictasyst.lk`, type **Website User**, role **LK Timeclock Agent** only.
   On the user: *Settings → API Access → Generate Keys*. Keep the key and secret.
3. Make sure each Employee has the person's work e-mail in **Company Email**, **User ID** or
   **Personal Email**. The agent matches on that.
4. HR → *LK Daily Activity* lists app and website time (HR Manager can read; filter by employee and
   date, or use *Report view* and pick columns from *Items* to total by app).

## Install on a staff member's PC

Download `activitywatch-v0.14.1-windows-x86_64-setup.exe` from
https://github.com/ActivityWatch/activitywatch/releases. Then, signed in as the staff member, open
PowerShell **as administrator** in this folder:

```powershell
.\Install-Timeclock.ps1 -Email nimal@codexlk.com -ApiKey <key> -ApiSecret <secret> `
    -TrackUsage -ActivityWatchSetup .\activitywatch-v0.14.1-windows-x86_64-setup.exe
```

Then sign out and back in. A grey dot (clocked out) appears in the tray; click it and choose
**Clock in** (it turns green). For website time, add **ActivityWatch Web Watcher** from the Chrome Web
Store in Chrome or Edge (Firefox: Mozilla add-ons, and accept its data notice). Without it, app time
still works and website time stays empty.

Options: `-IdleMinutes 5`, `-AutoClockOutMinutes 60` (0 = never), `-Mode auto` (clock in
automatically at sign-in, for company PCs), `-WindowsUser PC01\nimal` (default: whoever is signed
in), `-AddBrowserPolicy` (force-install the browser extension; only works on Entra ID / domain /
Intune-managed PCs), `-ConfigFile <path>`. Run again to change settings.

Check `C:\ProgramData\ICTAsyst\Timeclock\timeclock.log`, then HR → Employee Checkin.

## Pieces

- `Timeclock.ps1`: the tray app (checks lock and idle every 15 s), the SYSTEM sign-out handler and
  the sender. Check-ins are queued in `C:\ProgramData\ICTAsyst\Timeclock\queue` and sent in batches,
  so an offline laptop keeps its times and sends later. Clocked-in periods are kept in
  `%LOCALAPPDATA%\ICTAsyst\Timeclock\periods.json` for 7 days.
- `Install-Timeclock.ps1` / `Uninstall-Timeclock.ps1`.
- Scheduled tasks (folder *ICT Asyst*): `Timeclock session` (tray app at sign-in), `Timeclock
  sign-out` (Winlogon event 7002), `Timeclock send` (start-up and every 30 min).
- Server: `apps/ictasyst_lk/ictasyst_lk/hr/timeclock_api.py`: `log_events` (check-ins), `log_usage`
  (daily totals, replacing the same person/PC/day) and the Attendance lunch rule.

## Limits worth knowing

- **Not yet run on Windows.** The server logic has tests (`tests/test_timeclock.py`); try the agent on
  one PC before rolling out.
- The API key is on each PC and the person can read it, so someone technical could post check-ins
  for another person. The key can only create check-ins and activity totals, and each record shows
  the PC name. To rotate it, generate new keys and run the installer again.
- On their own PC a person can stop or remove the agent. HR sees that as missing check-ins.
- If the PC loses power while clocked in, the period ends at the last minute saved, and Frappe HR
  may show a missing OUT for HR to fix.
- App names are Windows program names (`chrome.exe`, `EXCEL.EXE`). Website time only counts while the
  browser is the active window and the person is not idle.
- App and website totals are deleted after 365 days (site config `lk_activity_retention_days`).
- Lock detection looks for the Windows lock screen (LogonUI) in the person's session.

## Privacy (Sri Lanka PDPA No. 9 of 2022)

These are personal devices, so give staff the written notice **before** installing, and get their
signed agreement. `STAFF-NOTICE.md` is a draft to adapt.
