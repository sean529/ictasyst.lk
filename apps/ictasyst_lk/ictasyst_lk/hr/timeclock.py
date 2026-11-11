"""Sign-in / lock / idle events from the Windows timeclock agent become Employee Checkins.

The agent (agents/windows-timeclock) posts batches to
  POST /api/method/ictasyst_lk.hr.timeclock_api.log_events
with the API key of a user that has only the "LK Timeclock Agent" role.

Each event is {"email", "event", "time" (ISO 8601 with offset, normally UTC), "device"}.
clockin / logon / unlock / active  -> IN
clockout / logoff / lock / idle / shutdown -> OUT

Frappe HR then turns the check-ins into attendance and working hours through a
Shift Type set to "Strictly based on Log Type in Employee Checkin".
Nothing about apps, windows, keystrokes or screens is collected.
"""

from __future__ import annotations

import datetime as dt
from zoneinfo import ZoneInfo

AGENT_ROLE = "LK Timeclock Agent"
IN_EVENTS = {"clockin", "logon", "unlock", "active"}
OUT_EVENTS = {"clockout", "logoff", "lock", "idle", "shutdown"}
MAX_BATCH = 500
MAX_AGE_DAYS = 31
MAX_FUTURE = dt.timedelta(minutes=10)


# ---- pure helpers (tested without Frappe) ----


def log_type_for(event: str) -> str | None:
	event = (event or "").strip().lower()
	if event in IN_EVENTS:
		return "IN"
	if event in OUT_EVENTS:
		return "OUT"
	return None


def to_local(value: str, tz: str) -> dt.datetime:
	"""ISO 8601 time -> naive datetime in the site's time zone (how Frappe stores Datetime).

	A time without an offset is taken as UTC.
	"""
	parsed = dt.datetime.fromisoformat(str(value).strip().replace("Z", "+00:00"))
	if parsed.tzinfo is None:
		parsed = parsed.replace(tzinfo=dt.timezone.utc)
	return parsed.astimezone(ZoneInfo(tz)).replace(tzinfo=None, microsecond=0)


def plan(events: list[dict], tz: str, now: dt.datetime, last_type: dict[str, str | None]) -> tuple[list, list]:
	"""Decide which events become check-ins.

	events     agent events; "email" already resolved to "employee" (None if unknown)
	now        current naive local time
	last_type  employee -> log type of their latest existing check-in (updated in place)

	Returns (rows to insert, [(index, reason)] skipped). A repeat of the same log type
	(lock then idle, unlock then active) is skipped so IN and OUT stay paired.
	"""
	parsed, skipped = [], []
	for i, ev in enumerate(events):
		log_type = log_type_for(ev.get("event"))
		if not log_type:
			skipped.append((i, "unknown event"))
			continue
		if not ev.get("employee"):
			skipped.append((i, "no employee for e-mail"))
			continue
		try:
			when = to_local(ev.get("time"), tz)
		except (TypeError, ValueError):
			skipped.append((i, "bad time"))
			continue
		if when > now + MAX_FUTURE or when < now - dt.timedelta(days=MAX_AGE_DAYS):
			skipped.append((i, "time out of range"))
			continue
		parsed.append((when, i, ev["employee"], log_type, ev))

	rows = []
	for when, i, employee, log_type, ev in sorted(parsed, key=lambda p: (p[0], p[1])):
		if last_type.get(employee) == log_type:
			skipped.append((i, "repeat of " + log_type))
			continue
		last_type[employee] = log_type
		device = " ".join(str(x) for x in (ev.get("device"), ev.get("event")) if x)[:140]
		rows.append({"index": i, "employee": employee, "log_type": log_type, "time": when, "device_id": device})
	return rows, sorted(skipped)


# ---- app and website totals (ActivityWatch) ----

MAX_ITEMS = 50
MIN_SECONDS = 60


def site_domain(value: str) -> str:
	"""Keep only the host of a web address, so paths and query strings never reach the server."""
	value = str(value or "").strip().lower()
	if "://" in value:
		value = value.split("://", 1)[1]
	value = value.split("/", 1)[0].split("?", 1)[0].split("#", 1)[0].rsplit("@", 1)[-1].split(":", 1)[0]
	return value[4:] if value.startswith("www.") else value


def usage_items(apps, sites) -> list[dict]:
	"""Daily totals -> child rows. Merges duplicates, drops under a minute, keeps the top 50 of each kind."""
	rows = []
	for kind, entries, clean in (("App", apps, lambda v: str(v or "").strip()), ("Website", sites, site_domain)):
		totals: dict[str, float] = {}
		for e in entries or []:
			if not isinstance(e, dict):
				continue
			name = clean(e.get("name"))[:140]
			try:
				seconds = min(max(float(e.get("seconds") or 0), 0), 86400)
			except (TypeError, ValueError):
				continue
			if name:
				totals[name] = totals.get(name, 0) + seconds
		top = sorted(((s, n) for n, s in totals.items() if s >= MIN_SECONDS), key=lambda x: (-x[0], x[1]))
		rows += [{"kind": kind, "item": n, "minutes": round(s / 60, 1)} for s, n in top[:MAX_ITEMS]]
	return rows


def usage_date(value, today: dt.date) -> dt.date | None:
	try:
		day = dt.date.fromisoformat(str(value)[:10])
	except ValueError:
		return None
	return day if today - dt.timedelta(days=MAX_AGE_DAYS) <= day <= today + dt.timedelta(days=1) else None


# ---- lunch break and daily hours (Attendance) ----


def break_minutes(logs: list[tuple[dt.datetime, str]]) -> float:
	"""Minutes between each OUT and the next IN, from the first IN to the last OUT of the day."""
	total, out_at = 0.0, None
	for when, log_type in sorted(logs):
		if log_type == "OUT":
			out_at = out_at or when
		elif log_type == "IN" and out_at:
			total += (when - out_at).total_seconds() / 60
			out_at = None
	return total


def lunch_adjusted_hours(working_hours: float, logs, lunch_minutes: int) -> float:
	"""Take off the part of the lunch break the person did not clock out for."""
	if not lunch_minutes or not working_hours:
		return working_hours or 0
	short = max(0.0, lunch_minutes - break_minutes(logs))
	return round(max(0.0, working_hours - short / 60), 2)


def day_status(hours: float, half_day_below: float, absent_below: float, current: str) -> str:
	"""Status from the Shift Type's thresholds (0 = not used). Leaves On Leave / Work From Home alone."""
	if current not in ("Present", "Half Day", "Absent"):
		return current
	if absent_below and hours < absent_below:
		return "Absent"
	if half_day_below and hours < half_day_below:
		return "Half Day"
	return "Present"
