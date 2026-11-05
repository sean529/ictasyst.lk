"""Creates the Sri Lankan payroll set-up. Safe to run again: it only adds what is missing."""

import frappe
from frappe.custom.doctype.custom_field.custom_field import create_custom_fields

CUSTOM_FIELDS = {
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
	]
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


def setup():
	create_custom_fields(CUSTOM_FIELDS, update=True)
	create_salary_components()
	create_leave_policy()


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
