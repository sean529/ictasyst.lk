from decimal import Decimal

import frappe
from frappe import _
from frappe.utils import getdate

from ictasyst_lk.banking.salary_batch import Payee, problems, to_csv


@frappe.whitelist()
def download(payroll_entry: str):
	frappe.has_permission("Payroll Entry", "read", payroll_entry, throw=True)
	entry = frappe.get_doc("Payroll Entry", payroll_entry)
	slips = frappe.get_all(
		"Salary Slip",
		filters={"payroll_entry": payroll_entry, "docstatus": 1},
		fields=["employee", "employee_name", "rounded_total", "net_pay"],
		order_by="employee",
	)
	if not slips:
		frappe.throw(_("Submit the salary slips of {0} first.").format(payroll_entry))

	payees = []
	for s in slips:
		emp = frappe.db.get_value(
			"Employee",
			s.employee,
			["bank_ac_no", "lk_bank_account_name", "lk_bank_code", "lk_bank_branch_code", "employee_name"],
			as_dict=True,
		)
		payees.append(
			Payee(
				employee=s.employee,
				account_no=(emp.bank_ac_no or "").strip(),
				account_name=(emp.lk_bank_account_name or emp.employee_name or "").strip(),
				bank_code=(emp.lk_bank_code or "").strip(),
				branch_code=(emp.lk_bank_branch_code or "").strip(),
				amount=Decimal(str(s.rounded_total or s.net_pay)),
			)
		)

	issues = problems(payees)
	if issues:
		frappe.throw("<br>".join(issues), title=_("Fix employee bank details first"))

	end = getdate(entry.end_date)
	frappe.response["filename"] = f"sampath-salary-{end:%Y-%m}.csv"
	frappe.response["filecontent"] = to_csv(payees, end)
	frappe.response["type"] = "download"
