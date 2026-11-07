# Windows timeclock agent

Records when staff **sign in, lock, unlock, go idle and sign out** on their Windows PC and sends
those times to Frappe HR at https://erp.ictasyst.lk as **Employee Checkins**. Frappe HR's
auto attendance then turns them into attendance and hours worked.

It records only: the event, the time, the PC name and the person's work e-mail.
It does **not** record apps, window titles, websites, keystrokes or screenshots.

| Windows event | Check-in |
|---|---|
| sign-in, unlock, back from idle | IN |
| lock, 15 min idle (time of last input), sign-out | OUT |

## Why this and not an existing tool

Checked first (project rule):

- **ActivityWatch** (MPL-2.0, ~19k stars) records apps and window titles locally per PC. Too much
  for "when did they work", has no central server, and would need a written consent process.
  Kept as an option if per-app time is ever wanted.
- **Kimai / other timesheet apps** need staff to start and stop timers by hand and keep a second
  system next to Frappe HR.
- **Frappe HR Employee Checkin + Shift Type** already does attendance, late entry, early exit and
  working hours from IN/OUT logs, and is what biometric devices feed. So the agent only needs to
  produce those logs. It is plain PowerShell (built into Windows), no install or licence.

## Pieces

- `Timeclock.ps1` runs per signed-in user (watches lock and idle every 15 s) and as SYSTEM for sign-out.
  Events are queued in `C:\ProgramData\ICTAsyst\Timeclock\queue` and sent in batches, so an offline
  laptop keeps its times and sends later.
- `Install-Timeclock.ps1` / `Uninstall-Timeclock.ps1`, run as administrator on each PC.
- Server side: `apps/ictasyst_lk/ictasyst_lk/hr/timeclock_api.py` (`log_events`), matching the e-mail to
  an active Employee's company e-mail, user ID or personal e-mail. Repeats (lock then idle) and
  check-ins already stored are skipped.

Scheduled tasks created (folder *ICT Asyst*): `Timeclock session` (at any user's sign-in),
`Timeclock sign-out` (Winlogon event 7002), `Timeclock send` (start-up and every 30 min).

## One-time set-up in ERPNext

1. `bench --site erp.ictasyst.lk migrate` after pulling this branch. It creates the role **LK Timeclock Agent**.
2. Create a user `timeclock@ictasyst.lk`, type **Website User**, role **LK Timeclock Agent** only.
   On the user: *Settings → API Access → Generate Keys*. Keep the key and secret.
3. **Shift Type** (HR → Shift Type), e.g. "Office":
   - Start/End time: your working hours
   - *Determine Check-in and Check-out*: **Strictly based on Log Type in Employee Checkin**
   - *Working Hours Calculation Based On*: **Every Valid Check-in and Check-out**
   - *Enable Auto Attendance* on; *Process Attendance After*: the go-live date
   - Half day / absent thresholds as you want
4. Set that shift as **Default Shift** on each Employee (or Shift Assignment).

## Install on a PC

From an elevated PowerShell in this folder:

```powershell
.\Install-Timeclock.ps1 -ApiKey <key> -ApiSecret <secret>
```

Options: `-IdleMinutes 15`, `-EmailDomain codexlk.com`, `-Server https://erp.ictasyst.lk`,
or `-ConfigFile <path>` to copy a ready `config.json`. It starts at each user's next sign-in.
Check `C:\ProgramData\ICTAsyst\Timeclock\timeclock.log`, then HR → Employee Checkin.

Which e-mail is used: a `UserMap` entry in `config.json` (`"PC01\\nimal": "nimal@codexlk.com"`), else
the Windows sign-in name if the PC is Entra ID / domain joined (`whoami /upn`), else
`<windows username>@codexlk.com`.

For many PCs: deploy the three files and run the installer from Intune (Win32 app or platform
script, running as System) or GPO. Sign the scripts with a code-signing certificate if
PowerShell execution policy is enforced.

## Limits worth knowing

- The API key is on each PC and readable by its users, so someone technical could post
  check-ins for another person. The key can only create check-ins (nothing else), and each
  check-in shows the PC name. Rotate the key by generating new ones and re-running the installer.
- If a PC is switched off at the wall or crashes, there is no OUT for that session; HR sees the
  missing OUT in the attendance and can fix it.
- Lock detection looks for the Windows lock screen (LogonUI) in the user's session.
- Tested logic on the server side (`tests/test_timeclock.py`); the PowerShell needs a check on one
  real PC before rolling out.

## Privacy (Sri Lanka PDPA No. 9 of 2022)

Give staff a written notice before switching it on: `STAFF-NOTICE.md` is a draft to adapt.
