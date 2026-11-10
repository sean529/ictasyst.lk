"""HTTP endpoint for the Windows timeclock agent. Logic lives in timeclock.py."""

import datetime as dt

import frappe
from frappe.utils import get_system_timezone, now_datetime

from ictasyst_lk.hr.timeclock_auth import device_employee
from ictasyst_lk.hr.timeclock import (
	AGENT_ROLE,
	MAX_BATCH,
	day_status,
	lunch_adjusted_hours,
	plan,
	to_local,
	usage_date,
	usage_items,
)


def _safe_local(value, tz):
	try:
		return to_local(value, tz)
	except (TypeError, ValueError):
		return None


def _employees_by_email(emails: set[str]) -> dict[str, str]:
	found = {}
	for field in ("company_email", "user_id", "personal_email"):
		for row in frappe.get_all(
			"Employee",
			filters={field: ["in", list(emails)], "status": "Active"},
			fields=["name", field],
		):
			found.setdefault((row[field] or "").lower(), row["name"])
	return found


def _last_type_before(employee: str, when: dt.datetime) -> str | None:
	row = frappe.get_all(
		"Employee Checkin",
		filters={"employee": employee, "time": ["<=", when]},
		fields=["log_type"],
		order_by="time desc",
		limit=1,
	)
	return row[0]["log_type"] if row else None


def _caller():
	"""Employee fixed by the PC's device sign-in, or None for the older shared API key (role checked)."""
	employee = device_employee()
	if not employee:
		frappe.only_for(AGENT_ROLE)
	return employee


@frappe.whitelist(allow_guest=True, methods=["POST"])
def log_events(events=None):
	"""Store a batch of agent events. Returns how many were stored and which were skipped and why.

	The agent drops every event in the reply (stored or skipped); it only keeps a batch
	for retry when the request itself fails.
	"""
	fixed = _caller()
	if isinstance(events, str):
		events = frappe.parse_json(events)
	if not isinstance(events, list):
		frappe.throw("events must be a list")
	events = [e if isinstance(e, dict) else {} for e in events[:MAX_BATCH]]

	if fixed:
		for e in events:
			e["employee"] = fixed
	else:
		emails = {str(e.get("email") or "").strip().lower() for e in events} - {""}
		by_email = _employees_by_email(emails) if emails else {}
		for e in events:
			e["employee"] = by_email.get(str(e.get("email") or "").strip().lower())

	tz = get_system_timezone()
	now = now_datetime()
	last_type = {}
	for e in events:
		emp = e["employee"]
		if emp and emp not in last_type:
			times = [_safe_local(x.get("time"), tz) for x in events if x["employee"] == emp]
			last_type[emp] = _last_type_before(emp, min([t for t in times if t] or [now]))

	rows, skipped = plan(events, tz, now, last_type)
	stored = 0
	for row in rows:
		if frappe.db.exists("Employee Checkin", {"employee": row["employee"], "time": row["time"]}):
			skipped.append((row["index"], "already stored"))
			continue
		frappe.get_doc(
			{
				"doctype": "Employee Checkin",
				"employee": row["employee"],
				"log_type": row["log_type"],
				"time": row["time"],
				"device_id": row["device_id"],
			}
		).insert(ignore_permissions=True)
		stored += 1

	if stored:
		_touch_last_sync()
	return {
		"received": len(events),
		"stored": stored,
		"skipped": [{"index": i, "reason": r} for i, r in sorted(skipped)],
	}




@frappe.whitelist(allow_guest=True, methods=["POST"])
def log_usage(days=None):
	"""Store daily app and website totals. Each day sent replaces that day's record for the PC.

	days: [{"email", "device", "date": "YYYY-MM-DD", "active_seconds",
	        "apps": [{"name", "seconds"}], "sites": [{"name", "seconds"}]}]
	"""
	fixed = _caller()
	if isinstance(days, str):
		days = frappe.parse_json(days)
	if not isinstance(days, list):
		frappe.throw("days must be a list")
	days = [d for d in days[:14] if isinstance(d, dict)]

	emails = {str(d.get("email") or "").strip().lower() for d in days} - {""}
	by_email = _employees_by_email(emails) if emails and not fixed else {}
	today = now_datetime().date()
	stored, skipped = 0, []
	for i, d in enumerate(days):
		employee = fixed or by_email.get(str(d.get("email") or "").strip().lower())
		day = usage_date(d.get("date"), today)
		if not employee or not day:
			skipped.append({"index": i, "reason": "no employee for e-mail" if not employee else "bad date"})
			continue
		device = str(d.get("device") or "")[:140]
		name = frappe.db.get_value("LK Daily Activity", {"employee": employee, "date": day, "device": device})
		doc = frappe.get_doc("LK Daily Activity", name) if name else frappe.new_doc("LK Daily Activity")
		doc.update({"employee": employee, "date": day, "device": device})
		try:
			doc.active_minutes = round(min(max(float(d.get("active_seconds") or 0), 0), 86400) / 60, 1)
		except (TypeError, ValueError):
			doc.active_minutes = 0
		doc.set("items", usage_items(d.get("apps"), d.get("sites")))
		doc.save(ignore_permissions=True)
		stored += 1
	return {"received": len(days), "stored": stored, "skipped": skipped}


def delete_old_activity():
	"""Daily: delete app and website totals older than lk_activity_retention_days (default 365)."""
	from frappe.utils import add_days, today

	days = int(frappe.conf.get("lk_activity_retention_days") or 365)
	for name in frappe.get_all("LK Daily Activity", filters={"date": ["<", add_days(today(), -days)]}, pluck="name"):
		frappe.delete_doc("LK Daily Activity", name, ignore_permissions=True, force=True)


FLEX_SHIFT = "Flexible 8 hours"


def _touch_last_sync():
	"""Frappe HR only turns check-ins into attendance up to the shift's "Last Sync of Checkin"."""
	if frappe.get_meta("Shift Type").has_field("auto_update_last_sync"):
		return
	for name in frappe.get_all("Shift Type", filters={"enable_auto_attendance": 1}, pluck="name"):
		frappe.db.set_value("Shift Type", name, "last_sync_of_checkin", now_datetime(), update_modified=False)


def attendance_lunch(doc, method=None):
	"""Attendance validate hook: apply the shift's unpaid lunch break, then re-check the status."""
	if not doc.shift or not doc.working_hours or doc.get("lk_lunch_applied"):
		return
	shift = frappe.get_cached_doc("Shift Type", doc.shift)
	lunch = int(shift.get("lk_lunch_minutes") or 0)
	if not lunch:
		return
	logs = frappe.get_all(
		"Employee Checkin",
		filters={"employee": doc.employee, "time": ["between", [f"{doc.attendance_date} 00:00:00", f"{doc.attendance_date} 23:59:59"]]},
		fields=["time", "log_type"],
	)
	hours = lunch_adjusted_hours(doc.working_hours, [(r.time, r.log_type) for r in logs], lunch)
	doc.working_hours = hours
	doc.lk_lunch_applied = 1
	doc.status = day_status(
		hours,
		shift.working_hours_threshold_for_half_day or 0,
		shift.working_hours_threshold_for_absent or 0,
		doc.status,
	)


@frappe.whitelist(allow_guest=True, methods=["GET"])
def latest_release(current=None):
	"""Newest published agent release: {version, url, sha256, notes}, or {} if there is none."""
	from packaging.version import InvalidVersion, Version

	best = None
	for r in frappe.get_all(
		"LK Timeclock Release", filters={"published": 1}, fields=["version", "installer", "sha256", "notes"]
	):
		try:
			v = Version(r.version)
		except InvalidVersion:
			continue
		if r.sha256 and (best is None or v > best[0]):
			best = (v, r)
	if not best:
		return {}
	r = best[1]
	return {
		"version": r.version,
		"url": frappe.utils.get_url(r.installer),
		"sha256": r.sha256,
		"notes": r.notes or "",
	}
