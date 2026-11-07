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
