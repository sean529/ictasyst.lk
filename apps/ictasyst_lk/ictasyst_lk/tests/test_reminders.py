import sys
import types

# reminders imports frappe at module level; stub it for these pure tests.
sys.modules.setdefault("frappe", types.ModuleType("frappe"))
fu = types.ModuleType("frappe.utils")
fu.add_days = fu.getdate = fu.today = None
sys.modules.setdefault("frappe.utils", fu)

from ictasyst_lk.sales.reminders import parse_stages, stage_due  # noqa: E402


def test_parse_stages():
	assert parse_stages("14, 1,7") == [1, 7, 14]
	assert parse_stages("") == [1, 7, 14, 30]


def test_stage_due_sends_each_stage_once():
	stages = [1, 7, 14, 30]
	assert stage_due(0, stages, 0) is None
	assert stage_due(1, stages, 0) == 1
	assert stage_due(3, stages, 1) is None
	assert stage_due(8, stages, 1) == 7


def test_stage_due_skips_to_latest_after_downtime():
	# Server off for weeks: one email for the latest stage, not a burst.
	assert stage_due(20, [1, 7, 14, 30], 1) == 14
