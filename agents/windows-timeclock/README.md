# ICT Asyst Agent (Windows)

Shown to staff as **ICT Asyst Agent** from 1.1.0 (it was "ICT Asyst Timeclock"). From 1.2.0 the files,
install folder, scheduled tasks and uninstall entry are named Agent too. A PC updating from 1.1.0 or older
keeps its sign-in and any open clock-in; the old Timeclock folders are removed at the next update check.
The ERP side (LK Timeclock Device / Release, `timeclock_api`) keeps its names so older agents can still update.

For staff working on **their own Windows PCs**. One setup .exe installs it. The person signs in once
with their **work Microsoft account**, then uses **Clock in / Clock out** in the tray.
**Nothing is tracked while clocked out.** New versions published in the ERP install themselves.
While clocked in:

1. **Working time:** clock in, clock out, lock, unlock, and breaks (no mouse or keyboard for
   **5 minutes**) go to Frappe HR at https://erp.ictasyst.lk as **Employee Checkins**. Breaks and
   idle time are not counted as work. Frappe HR's auto attendance turns these into attendance
   and hours worked (see *Hours and lunch* below).
2. **App and website time**: [ActivityWatch](https://activitywatch.net) (open source,
   MPL-2.0) runs on the PC. The agent sends **daily totals inside clocked-in time only** (every 10 minutes while clocked in, and at clock-out) to
   **LK Daily Activity**: active minutes, minutes per app (e.g. `EXCEL.EXE`) and minutes per
   website domain (e.g. `docs.google.com`).

After **60 minutes** away (idle or locked), the agent clocks the person out at the time they left and
shows a message. Each sign-in starts clocked out.

**Clock-in reminder (1.3.0):** while someone is clocked out, a small window at the bottom right asks them to
clock in when they sign in to Windows, and again whenever they come back after being away (locked, or 5+ minutes
without mouse or keyboard). It has **Clock in** and **Not now**; "Not now" leaves it until they are next away.

What stays on the PC: window titles and full web addresses (ActivityWatch keeps them locally; the
person can open them from the tray menu). Nothing records keystrokes or screens. Other Windows
accounts on the same PC (family members) see the icon with a grey dot and record nothing unless someone signs in
with a work Microsoft account.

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

## One-time set-up

1. **ERP:** `bench --site erp.ictasyst.lk migrate` after deploying. It creates **LK Timeclock Device**,
   **LK Timeclock Release**, **LK Daily Activity** and the **Flexible 8 hours** shift.
2. **Microsoft Entra** (the app the ERP's Microsoft sign-in uses, client id `957eaf27-...`):
   *Authentication → Add a platform → Mobile and desktop applications*, custom redirect URI
   `http://localhost`. No secret is needed for this; the agent uses PKCE.
3. Each Employee needs either the Microsoft ID (`Microsoft 365 ID`, filled by the staff sync) or their
   work e-mail in **Company Email**, **User ID** or **Personal Email**. `@ictasyst.com.au` sign-ins also
   match `@ictasyst.lk` when site config `lk_sso_domain_map` is `{"ictasyst.com.au": "ictasyst.lk"}`.
4. HR → *LK Daily Activity* lists app and website time; *LK Timeclock Device* lists signed-in PCs.

## Install on a staff member's PC

Send them `ICTAsyst-Agent-Setup-<version>.exe`. They double-click it (Windows asks for admin
rights), read and accept the notice, and finish. ActivityWatch is installed with it. Then:

1. Click the ICT Asyst icon in the tray (grey corner dot = clocked out) → **Sign in with Microsoft...** → sign in with the work account in the
   browser. The ERP checks the account and links this PC to their Employee record.
2. **Clock in** (the corner dot turns green) and **Clock out** when they stop.
3. For website time, add **ActivityWatch Web Watcher** from the Chrome Web Store in Chrome or Edge
   (Firefox: Mozilla add-ons, and accept its data notice). Without it, app time still works.

Silent install for IT: `ICTAsyst-Agent-Setup-1.0.0.exe /S`. Uninstall from *Settings → Apps*, or
`"C:\Program Files\ICTAsyst\Agent\Uninstall.exe" /S`.

No passwords or API keys are on the PC. Each sign-in gets its own device key, stored encrypted (Windows
DPAPI) in that Windows account's profile. **To cut a PC off** (someone leaves, a laptop is lost): HR →
LK Timeclock Device → tick **Disabled**. The agent signs out at its next send.

## Building and publishing a new version

```bash
cd agents/windows-timeclock/installer
./build.sh 1.1.0 ~/Downloads/activitywatch-v0.14.1-windows-x86_64-setup.exe
```

It needs NSIS (`apt install nsis` on Linux, or NSIS for Windows) and writes
`dist/ICTAsyst-Agent-Setup-1.3.0.exe`. Then in the ERP: **LK Timeclock Release → New**, version
`1.1.0`, attach the .exe (public), tick **Published**, save. The ERP works out the SHA-256.

Every PC checks 5 minutes after start-up and every 12 hours (task *Agent update*, as SYSTEM). If there
is a newer published version it downloads it from erp.ictasyst.lk only, refuses it unless the SHA-256
matches, installs it silently, and the tray app restarts itself on the new version. Anyone clocked in
stays clocked in. *LK Timeclock Device → Agent version* shows which PCs have updated.

Untick **Published** to stop a release going out. To roll back, publish a fix with a higher version.

Once you have a code-signing certificate, sign the .exe (`osslsigncode` on Linux, `signtool` on
Windows) and build with the certificate's thumbprint passed to `Install-Agent.ps1 -SignerThumbprint`
(edit the `nsExec` line in `agent.nsi`); PCs then refuse updates not signed with it. Signing also
stops the Windows SmartScreen warning on first install.

## Pieces

- `Agent.ps1`: tray app (`-Watch`, checks lock and idle every 15 s, Microsoft sign-in, sends
  check-ins and activity) and updater (`-Update`). Per-user data in `%LOCALAPPDATA%\ICTAsyst\Agent`:
  `queue\` (check-ins not yet sent), `periods.json` (clocked-in periods, 7 days), `device.bin`
  (device key, encrypted), `agent.log`. Settings in `C:\ProgramData\ICTAsyst\Agent\config.json`.
- `Install-Agent.ps1` / `Uninstall-Agent.ps1`: run by the setup .exe.
- `installer/`: `agent.nsi` (NSIS script), `handover.ps1` (left in the old Timeclock folder when updating from 1.1.0 or older) and `build.sh`.
- Server (`apps/ictasyst_lk/ictasyst_lk/hr/`): `timeclock_auth.py` (`register_device`: checks the Microsoft
  ID token against the tenant's keys, links the PC to the Employee), `timeclock_api.py` (`log_events`,
  `log_usage`, `latest_release`, Attendance lunch rule).

## Limits worth knowing

- **Not yet run on Windows.** The server logic has tests (`tests/test_timeclock.py`); try the agent on
  one PC before rolling out.
- Check-ins are tied to the Microsoft account that signed in on that PC, so one person cannot post
  check-ins for another.
- The updater installs whatever the ERP publishes, as SYSTEM, on every PC. Only System Managers can
  publish releases; code-signing (above) adds a second check.
- On their own PC a person can stop or remove the agent. HR sees that as missing check-ins.
- Signing out of Windows or shutting down while clocked in clocks the person out. After a power cut,
  the clock-out is sent at the next start, at the last minute saved.
- App names are Windows program names (`chrome.exe`, `EXCEL.EXE`). Website time only counts while the
  browser is the active window and the person is not idle.
- App and website totals are deleted after 365 days (site config `lk_activity_retention_days`).
- Lock detection looks for the Windows lock screen (LogonUI) in the person's session.

## Privacy (Sri Lanka PDPA No. 9 of 2022)

These are personal devices. The setup shows `STAFF-NOTICE.md` and the person must tick that they
agree before it installs. Fill in its placeholders before building; you may still want a signed copy.
