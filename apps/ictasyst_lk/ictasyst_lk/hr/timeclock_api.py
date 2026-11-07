"""HTTP endpoint for the Windows timeclock agent. Logic lives in timeclock.py."""

import datetime as dt

import frappe
from frappe.utils import get_system_timezone, now_datetime

from ictasyst_lk.hr.timeclock import AGENT_ROLE, MAX_BATCH, plan, to_local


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


@frappe.whitelist(methods=["POST"])
def log_events(events=None):
	"""Store a batch of agent events. Returns how many were stored and which were skipped and why.

	The agent drops every event in the reply (stored or skipped); it only keeps a batch
	for retry when the request itself fails.
	"""
	frappe.only_for(AGENT_ROLE)
	if isinstance(events, str):
		events = frappe.parse_json(events)
	if not isinstance(events, list):
		frappe.throw("events must be a list")
	events = [e if isinstance(e, dict) else {} for e in events[:MAX_BATCH]]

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

	return {
		"received": len(events),
		"stored": stored,
		"skipped": [{"index": i, "reason": r} for i, r in sorted(skipped)],
	}


