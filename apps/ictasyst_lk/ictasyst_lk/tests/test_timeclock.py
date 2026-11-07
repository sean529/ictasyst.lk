import datetime as dt

from ictasyst_lk.hr.timeclock import log_type_for, plan, to_local

TZ = "Asia/Colombo"
NOW = dt.datetime(2026, 11, 7, 18, 0)


def ev(event, time, employee="EMP-1", device="PC01"):
	return {"event": event, "time": time, "employee": employee, "device": device}


def test_log_types():
	assert [log_type_for(e) for e in ("logon", "Unlock", "active")] == ["IN"] * 3
	assert [log_type_for(e) for e in ("logoff", "lock", "idle", "shutdown")] == ["OUT"] * 4
	assert log_type_for("keystroke") is None


def test_utc_to_colombo():
	assert to_local("2026-11-07T03:30:00Z", TZ) == dt.datetime(2026, 11, 7, 9, 0)
	assert to_local("2026-11-07T09:00:00.1234+05:30", TZ) == dt.datetime(2026, 11, 7, 9, 0)
	assert to_local("2026-11-07T03:30:00", TZ) == dt.datetime(2026, 11, 7, 9, 0)


def test_day_is_paired_and_repeats_dropped():
	events = [
		ev("logon", "2026-11-07T03:30:00Z"),
		ev("lock", "2026-11-07T07:00:00Z"),
		ev("idle", "2026-11-07T07:00:00Z"),  # watcher notices the same break
		ev("unlock", "2026-11-07T07:45:00Z"),
		ev("active", "2026-11-07T07:45:05Z"),
		ev("logoff", "2026-11-07T12:00:00Z"),
	]
	rows, skipped = plan(events, TZ, NOW, {})
	assert [(r["log_type"], r["time"].strftime("%H:%M")) for r in rows] == [
		("IN", "09:00"), ("OUT", "12:30"), ("IN", "13:15"), ("OUT", "17:30")
	]
	assert [i for i, _ in skipped] == [2, 4]
	assert rows[0]["device_id"] == "PC01 logon"


def test_out_of_order_batch_is_sorted_and_continues_from_existing():
	events = [ev("lock", "2026-11-07T07:00:00Z"), ev("unlock", "2026-11-07T06:00:00Z")]
	rows, skipped = plan(events, TZ, NOW, {"EMP-1": "IN"})
	# already IN, so the 11:30 unlock is a repeat; the 12:30 lock is stored
	assert [(r["index"], r["log_type"]) for r in rows] == [(0, "OUT")]
	assert skipped == [(1, "repeat of IN")]


def test_rejects_unknown_bad_and_out_of_range():
	events = [
		ev("logon", "2026-11-07T03:30:00Z", employee=None),
		ev("screenshot", "2026-11-07T03:30:00Z"),
		ev("logon", "not a time"),
		ev("logon", "2026-12-07T03:30:00Z"),
		ev("logon", "2026-09-01T03:30:00Z"),
	]
	rows, skipped = plan(events, TZ, NOW, {})
	assert rows == []
	assert [r for _, r in skipped] == [
		"no employee for e-mail", "unknown event", "bad time", "time out of range", "time out of range"
	]


def test_employees_tracked_separately():
	events = [ev("logon", "2026-11-07T03:30:00Z", "A"), ev("logon", "2026-11-07T03:31:00Z", "B")]
	rows, _ = plan(events, TZ, NOW, {})
	assert [r["employee"] for r in rows] == ["A", "B"]


def test_site_domain_drops_path_and_query():
	from ictasyst_lk.hr.timeclock import site_domain

	assert site_domain("https://www.Example.com:443/a/b?x=1#y") == "example.com"
	assert site_domain("mail.google.com") == "mail.google.com"
	assert site_domain("https://user:pw@intranet.local/x") == "intranet.local"


def test_usage_items_merge_filter_and_cap():
	from ictasyst_lk.hr.timeclock import usage_items

	apps = [{"name": "chrome.exe", "seconds": 600}, {"name": "chrome.exe", "seconds": 300},
		{"name": "notepad.exe", "seconds": 30}, {"name": "", "seconds": 900}, {"name": "x", "seconds": "bad"}]
	sites = [{"name": "https://docs.google.com/doc/1", "seconds": 120}, {"name": "docs.google.com", "seconds": 60}]
	assert usage_items(apps, sites) == [
		{"kind": "App", "item": "chrome.exe", "minutes": 15.0},
		{"kind": "Website", "item": "docs.google.com", "minutes": 3.0},
	]
	many = [{"name": f"app{i}", "seconds": 100 + i} for i in range(80)]
	assert len(usage_items(many, [])) == 50


def test_usage_date_range():
	from ictasyst_lk.hr.timeclock import usage_date

	today = dt.date(2026, 11, 7)
	assert usage_date("2026-11-06", today) == dt.date(2026, 11, 6)
	assert usage_date("2026-11-08", today) == dt.date(2026, 11, 8)  # PC a time zone ahead
	assert usage_date("2026-12-01", today) is None
	assert usage_date("junk", today) is None
