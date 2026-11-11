"""Creates the Sri Lankan payroll set-up. Safe to run again: it only adds what is missing."""

from pathlib import Path

import frappe
from frappe.custom.doctype.custom_field.custom_field import create_custom_fields

TEMPLATES = Path(__file__).resolve().parent.parent / "templates_print"

CUSTOM_FIELDS = {
	"Company": [
		{
			"fieldname": "lk_settings_section",
			"label": "Sri Lanka settings",
			"fieldtype": "Section Break",
			"insert_after": "default_currency",
			"collapsible": 1,
		},
		{
			"fieldname": "lk_send_overdue_reminders",
			"label": "Send overdue reminders",
			"fieldtype": "Check",
			"default": "0",
			"insert_after": "lk_settings_section",
			"description": "Emails customers about overdue invoices once a day, with the invoice attached.",
		},
		{
			"fieldname": "lk_reminder_days",
			"label": "Reminder days after due date",
			"fieldtype": "Data",
			"default": "1,7,14,30",
			"insert_after": "lk_send_overdue_reminders",
			"depends_on": "lk_send_overdue_reminders",
		},
	],
	"Sales Invoice": [
		{
			"fieldname": "lk_last_reminder_stage",
			"label": "Last reminder sent (days overdue)",
			"fieldtype": "Int",
			"insert_after": "due_date",
			"read_only": 1,
			"no_copy": 1,
			"allow_on_submit": 1,
		},
	],
	"Employee": [
		{
			"fieldname": "lk_payroll_section",
			"label": "Sri Lanka Payroll",
			"fieldtype": "Section Break",
			"insert_after": "payroll_cost_center",
			"collapsible": 1,
		},
		{
			"fieldname": "lk_epf_etf_applicable",
			"label": "EPF/ETF applies",
			"fieldtype": "Check",
			"default": "1",
			"insert_after": "lk_payroll_section",
			"description": "Untick for staff with no EPF/ETF, such as contract staff.",
		},
		{
			"fieldname": "lk_epf_etf_from",
			"label": "EPF/ETF from",
			"fieldtype": "Date",
			"insert_after": "lk_epf_etf_applicable",
			"depends_on": "lk_epf_etf_applicable",
			"description": "Optional. No EPF/ETF on salary slips ending before this date, e.g. during training months.",
		},
		{
			"fieldname": "lk_bank_code",
			"label": "Bank Code (CEFT)",
			"fieldtype": "Data",
			"length": 4,
			"insert_after": "lk_epf_etf_from",
			"description": "4-digit code of the employee's bank, e.g. 7278 Sampath, 7056 Commercial, 7135 People's, 7162 Nations Trust.",
		},
		{
			"fieldname": "lk_bank_branch_code",
			"label": "Bank Branch Code",
			"fieldtype": "Data",
			"insert_after": "lk_bank_code",
		},
		{
			"fieldname": "lk_bank_account_name",
			"label": "Name on Bank Account",
			"fieldtype": "Data",
			"insert_after": "lk_bank_branch_code",
			"description": "As the bank holds it. Defaults to the employee name.",
		},
		{
			"fieldname": "lk_entra_section",
			"label": "Microsoft 365",
			"fieldtype": "Section Break",
			"insert_after": "lk_bank_account_name",
			"collapsible": 1,
		},
		{
			"fieldname": "lk_entra_id",
			"label": "Microsoft 365 ID",
			"fieldtype": "Data",
			"read_only": 1,
			"no_copy": 1,
			"insert_after": "lk_entra_section",
			"description": "Filled by the daily sync from Microsoft 365. Name, work email, job title, department and mobile are kept in step with Microsoft.",
		},
		{
			"fieldname": "lk_details_missing",
			"label": "Details missing",
			"fieldtype": "Check",
			"no_copy": 1,
			"insert_after": "lk_entra_id",
			"description": "Created from Microsoft 365 with a placeholder gender and date of birth. Enter the real ones, then untick.",
		},
		{
			"fieldname": "lk_entra_disabled",
			"label": "Disabled in Microsoft 365",
			"fieldtype": "Check",
			"read_only": 1,
			"no_copy": 1,
			"insert_after": "lk_details_missing",
			"description": "The account is disabled or removed in Microsoft 365. Check whether the employee has left.",
		},
	],
	"Salary Component": [
		{
			"fieldname": "lk_epf_applicable",
			"label": "LK EPF/ETF Earnings",
			"fieldtype": "Check",
			"insert_after": "is_tax_applicable",
			"depends_on": "eval:doc.type=='Earning'",
			"description": "Counts towards total earnings for EPF (8% + 12%) and ETF (3%).",
		},
		{
			"fieldname": "lk_one_off_payment",
			"label": "LK One-off Payment (bonus)",
			"fieldtype": "Check",
			"insert_after": "lk_epf_applicable",
			"depends_on": "eval:doc.type=='Earning'",
			"description": "Not regular pay: left out of APIT Tax Table No. 01 and flagged for Table No. 03.",
		},
	],
	"Shift Type": [
		{
			"fieldname": "lk_lunch_minutes",
			"label": "Unpaid lunch break (minutes)",
			"fieldtype": "Int",
			"insert_after": "working_hours_calculation_based_on",
			"description": "If the day's check-ins show a shorter break than this, the difference is taken off working hours. 0 = off.",
		},
	],
	"Attendance": [
		{
			"fieldname": "lk_lunch_applied",
			"label": "Lunch break applied",
			"fieldtype": "Check",
			"read_only": 1,
			"no_copy": 1,
			"hidden": 1,
			"insert_after": "working_hours",
		},
	],
}

# name, abbreviation, type, EPF/ETF earnings, one-off, taxable
COMPONENTS = [
	("Basic Salary", "BS", "Earning", 1, 0, 1),
	("Fixed Allowance", "FA", "Earning", 1, 0, 1),
	("Transport Allowance", "TA", "Earning", 0, 0, 1),
	("Overtime", "OT", "Earning", 0, 0, 1),
	("Bonus", "BON", "Earning", 0, 1, 1),
	("EPF Employee 8%", "EPF8", "Deduction", 0, 0, 0),
	("APIT", "APIT", "Deduction", 0, 0, 0),
	("APIT (One-off)", "APIT1", "Deduction", 0, 0, 0),
	("EPF Employer 12%", "EPF12", "Employer Contribution", 0, 0, 0),
	("ETF Employer 3%", "ETF3", "Employer Contribution", 0, 0, 0),
]

# Shop and Office Employees Act: 14 days annual and 7 days casual leave.
# Sick leave is not set by that Act; 7 days is company policy and can be changed.
LEAVE_TYPES = [
	("Annual Leave", 14, 1),
	("Casual Leave", 7, 0),
	("Sick Leave", 7, 0),
]
LEAVE_POLICY = "Sri Lanka Standard"


def after_install():
	setup()


def after_migrate():
	setup()


ONBOARDING = [
	("Signed appointment letter and job description", "HR Manager", 0),
	("Copy of NIC and birth certificate", "HR Manager", 1),
	("Bank details: account no., bank and branch code, name on account", "HR Manager", 1),
	("EPF member number, or EPF registration form for first job", "HR Manager", 0),
	("Set EPF/ETF option and start date on the employee record", "HR Manager", 0),
	("Assign salary structure and Sri Lanka Standard leave policy", "HR Manager", 0),
	("Laptop, accounts and email set up", "System Manager", 0),
	("Emergency contact details", "HR Manager", 0),
]
SEPARATION = [
	("Resignation or termination letter on file", "HR Manager", 0),
	("Exit interview", "HR Manager", 0),
	("Return laptop, access cards and other assets", "HR Manager", 0),
	("Disable email and system accounts", "System Manager", 0),
	("Final salary with leave encashment (Full and Final Statement)", "HR Manager", 0),
	("Gratuity if 5+ years of service", "HR Manager", 0),
	("EPF/ETF records and certificate of service", "HR Manager", 0),
]


def setup():
	create_custom_fields(CUSTOM_FIELDS, update=True)
	create_salary_components()
	create_leave_policy()
	create_print_formats()
	set_default_print_formats()
	create_invoice_series()
	create_email_template()
	create_boarding_templates()
	create_timeclock_role()
	create_flexible_shift()


def create_timeclock_role():
	"""Role for the API user the Windows timeclock agent signs in with. It has no DocType
	permissions; the timeclock endpoint checks for it and writes the check-ins itself."""
	from ictasyst_lk.hr.timeclock import AGENT_ROLE

	if not frappe.db.exists("Role", AGENT_ROLE):
		frappe.get_doc({"doctype": "Role", "role_name": AGENT_ROLE, "desk_access": 0}).insert(
			ignore_permissions=True
		)


def create_flexible_shift():
	"""Any 8 hours in the day, with a 1-hour unpaid lunch. HR can change all of it on the Shift Type."""
	from ictasyst_lk.hr.timeclock_api import FLEX_SHIFT

	if frappe.db.exists("Shift Type", FLEX_SHIFT):
		return
	values = {
		"doctype": "Shift Type",
		"name": FLEX_SHIFT,
		"start_time": "00:00:00",
		"end_time": "23:59:59",
		"begin_check_in_before_shift_start_time": 0,
		"allow_check_out_after_shift_end_time": 0,
		"determine_check_in_and_check_out": "Strictly based on Log Type in Employee Checkin",
		"working_hours_calculation_based_on": "Every Valid Check-in and Check-out",
		"working_hours_threshold_for_half_day": 8,
		"working_hours_threshold_for_absent": 4,
		"lk_lunch_minutes": 60,
		"enable_auto_attendance": 1,
		"process_attendance_after": frappe.utils.today(),
		"last_sync_of_checkin": frappe.utils.now_datetime(),
	}
	if frappe.get_meta("Shift Type").has_field("auto_update_last_sync"):
		values["auto_update_last_sync"] = 1
	doc = frappe.get_doc(values)
	doc.flags.ignore_mandatory = True
	doc.insert(ignore_permissions=True)


def invoice_html() -> str:
	import base64

	logo = base64.b64encode((TEMPLATES / "logo.png").read_bytes()).decode()
	return (TEMPLATES / "sales_invoice.html").read_text().replace(
		"LOGO_DATA_URI", f"data:image/png;base64,{logo}"
	)


def create_print_formats():
	"""Kept in step with the repo: edit templates_print/sales_invoice.html, then bench migrate."""
	html = invoice_html()
	for name, doctype in (("ICT Asyst LK Invoice", "Sales Invoice"), ("ICT Asyst LK Quotation", "Quotation")):
		if frappe.db.exists("Print Format", name):
			if frappe.db.get_value("Print Format", name, "html") != html:
				frappe.db.set_value("Print Format", name, "html", html)
			continue
		frappe.get_doc(
			{
				"doctype": "Print Format",
				"name": name,
				"doc_type": doctype,
				"module": "ICT Asyst LK",
				"standard": "No",
				"custom_format": 1,
				"print_format_type": "Jinja",
				"html": html,
			}
		).insert(ignore_permissions=True)


def create_email_template():
	from ictasyst_lk.sales.reminders import TEMPLATE

	if frappe.db.exists("Email Template", TEMPLATE):
		return
	frappe.get_doc(
		{
			"doctype": "Email Template",
			"name": TEMPLATE,
			"subject": "Payment reminder: invoice {{ name }} is overdue",
			"use_html": 1,
			"response_html": (TEMPLATES / "payment_reminder.html").read_text(),
		}
	).insert(ignore_permissions=True)


def create_boarding_templates():
	for doctype, title, rows in (
		("Employee Onboarding Template", "Standard onboarding (Sri Lanka)", ONBOARDING),
		("Employee Separation Template", "Standard offboarding (Sri Lanka)", SEPARATION),
	):
		if frappe.db.exists(doctype, {"title": title}):
			continue
		frappe.get_doc(
			{
				"doctype": doctype,
				"title": title,
				"activities": [
					{"activity_name": name, "role": role, "required_for_employee_creation": required}
					for name, role, required in rows
				],
			}
		).insert(ignore_permissions=True)


def create_salary_components():
	for name, abbr, kind, epf, one_off, taxable in COMPONENTS:
		if frappe.db.exists("Salary Component", name):
			continue
		frappe.get_doc(
			{
				"doctype": "Salary Component",
				"salary_component": name,
				"salary_component_abbr": abbr,
				"type": kind,
				"is_tax_applicable": taxable,
				"lk_epf_applicable": epf,
				"lk_one_off_payment": one_off,
				# EPF, ETF and APIT are worked out from paid earnings, so no second pro-rating.
				"depends_on_payment_days": 1 if kind == "Earning" and name != "Bonus" else 0,
				"remove_if_zero_valued": 1,
			}
		).insert(ignore_permissions=True)


def create_leave_policy():
	for name, days, carry_forward in LEAVE_TYPES:
		if not frappe.db.exists("Leave Type", name):
			frappe.get_doc(
				{
					"doctype": "Leave Type",
					"leave_type_name": name,
					"max_leaves_allowed": days,
					"is_carry_forward": carry_forward,
				}
			).insert(ignore_permissions=True)

	if frappe.db.exists("Leave Policy", {"title": LEAVE_POLICY}):
		return
	policy = frappe.get_doc(
		{
			"doctype": "Leave Policy",
			"title": LEAVE_POLICY,
			"leave_policy_details": [
				{"leave_type": name, "annual_allocation": days} for name, days, _ in LEAVE_TYPES
			],
		}
	).insert(ignore_permissions=True)
	if policy.meta.is_submittable:
		policy.submit()


INVOICE_SERIES = "INV-.######"
# The old system's last invoice was INV-000244; ERPNext continues from INV-000250.
INVOICE_FIRST_NUMBER = 250


def set_default_print_formats():
	from frappe.custom.doctype.property_setter.property_setter import make_property_setter

	for doctype, name in (("Sales Invoice", "ICT Asyst LK Invoice"), ("Quotation", "ICT Asyst LK Quotation")):
		if frappe.get_meta(doctype).default_print_format != name:
			make_property_setter(doctype, None, "default_print_format", name, "Data", for_doctype=True)


def create_invoice_series():
	"""Sales Invoices named INV-000250, INV-000251, ... Never moves the counter backwards."""
	from frappe.custom.doctype.property_setter.property_setter import make_property_setter

	options = (frappe.get_meta("Sales Invoice").get_field("naming_series").options or "").split("\n")
	if options[0] != INVOICE_SERIES:
		options = [INVOICE_SERIES] + [o for o in options if o and o != INVOICE_SERIES]
		make_property_setter("Sales Invoice", "naming_series", "options", "\n".join(options), "Text")
		make_property_setter("Sales Invoice", "naming_series", "default", INVOICE_SERIES, "Text")

	prefix = INVOICE_SERIES.split(".")[0]
	current = frappe.db.get_value("Series", prefix, "current", order_by="name")
	if current is None:
		frappe.db.sql("insert into `tabSeries` (name, current) values (%s, %s)", (prefix, INVOICE_FIRST_NUMBER - 1))
	elif int(current) < INVOICE_FIRST_NUMBER - 1:
		frappe.db.sql("update `tabSeries` set current = %s where name = %s", (INVOICE_FIRST_NUMBER - 1, prefix))
