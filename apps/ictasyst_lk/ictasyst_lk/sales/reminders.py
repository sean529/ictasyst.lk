"""Daily overdue-invoice reminders by email.

Off until a company ticks "Send overdue reminders" (Company > Sri Lanka settings).
Each invoice gets at most one email per stage (default 1, 7, 14 and 30 days overdue).
"""

import frappe
from frappe.utils import add_days, getdate, today

TEMPLATE = "LK Payment Reminder"


def parse_stages(text: str | None) -> list[int]:
	stages = sorted({int(x) for x in (text or "").replace(" ", "").split(",") if x.isdigit()})
	return stages or [1, 7, 14, 30]


def stage_due(days_overdue: int, stages: list[int], last_sent: int) -> int | None:
	"""The highest stage reached that is later than the last one sent, if any."""
	reached = [s for s in stages if s <= days_overdue and s > last_sent]
	return max(reached) if reached else None


def send_overdue_reminders():
	if not frappe.db.exists("Email Account", {"default_outgoing": 1, "enable_outgoing": 1}):
		return  # no outgoing email set up yet: nothing can be sent
	companies = frappe.get_all(
		"Company", filters={"lk_send_overdue_reminders": 1}, fields=["name", "lk_reminder_days"]
	)
	for company in companies:
		stages = parse_stages(company.lk_reminder_days)
		invoices = frappe.get_all(
			"Sales Invoice",
			filters={
				"company": company.name,
				"docstatus": 1,
				"outstanding_amount": [">", 0],
				"is_return": 0,
				"due_date": ["<=", add_days(today(), -min(stages))],
			},
			fields=["name", "due_date", "contact_email", "customer", "lk_last_reminder_stage"],
		)
		for inv in invoices:
			days = (getdate(today()) - getdate(inv.due_date)).days
			stage = stage_due(days, stages, inv.lk_last_reminder_stage or 0)
			if not stage or not inv.contact_email:
				continue
			try:
				_send(inv, days)
			except Exception:
				# One bad invoice or address must not stop the rest.
				frappe.db.rollback()
				frappe.log_error(title=f"Overdue reminder failed for {inv.name}")
				continue
			frappe.db.set_value("Sales Invoice", inv.name, "lk_last_reminder_stage", stage, update_modified=False)
			frappe.db.commit()


def _send(inv, days: int):
	doc = frappe.get_doc("Sales Invoice", inv.name)
	context = doc.as_dict()
	context["days_overdue"] = days
	template = frappe.get_doc("Email Template", TEMPLATE)
	frappe.sendmail(
		recipients=[inv.contact_email],
		subject=frappe.render_template(template.subject, context),
		message=frappe.render_template(template.response_html or template.response, context),
		reference_doctype="Sales Invoice",
		reference_name=inv.name,
		attachments=[frappe.attach_print("Sales Invoice", inv.name, print_format="ICT Asyst LK Invoice")],
	)
