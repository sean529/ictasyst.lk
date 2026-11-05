"""Adds EPF, ETF and APIT rows to Frappe HR salary slips for Sri Lankan companies.

Frappe HR calls these through `regional_overrides` (see hooks.py) after the salary
structure's earnings and deductions are calculated and before totals are set.
"""

import frappe
from frappe import _
from frappe.utils import flt
from hrms.payroll.doctype.salary_slip.salary_slip import get_salary_component_data

from ictasyst_lk.payroll import rules

EPF_EMPLOYEE = "EPF Employee 8%"
APIT = "APIT"
EPF_EMPLOYER = "EPF Employer 12%"
ETF_EMPLOYER = "ETF Employer 3%"
CALCULATED = {EPF_EMPLOYEE, APIT, EPF_EMPLOYER, ETF_EMPLOYER}


def _earnings(slip) -> list[rules.Earning]:
	rows = []
	for row in slip.get("earnings"):
		if row.do_not_include_in_total or row.salary_component in CALCULATED:
			continue
		flags = frappe.get_cached_value(
			"Salary Component",
			row.salary_component,
			["lk_epf_applicable", "lk_one_off_payment", "is_tax_applicable"],
			as_dict=True,
		)
		rows.append(
			rules.Earning(
				amount=flt(row.amount),
				epf_applicable=bool(flags.lk_epf_applicable),
				tax_applicable=bool(flags.is_tax_applicable),
				one_off=bool(flags.lk_one_off_payment),
			)
		)
	return rows


def _result(slip) -> rules.PayrollResult:
	# Same slip, both hooks: calculate once per pass.
	key = tuple(round(flt(r.amount), 2) for r in slip.get("earnings"))
	cached = getattr(slip, "_lk_payroll", None)
	if cached and cached[0] == key:
		return cached[1]
	emp = frappe.db.get_value(
		"Employee", slip.employee, ["lk_epf_etf_applicable", "lk_epf_etf_from"], as_dict=True
	) or frappe._dict(lk_epf_etf_applicable=1)
	epf = rules.epf_applies(slip.end_date, bool(emp.lk_epf_etf_applicable), emp.lk_epf_etf_from)
	result = rules.calculate(_earnings(slip), slip.end_date, epf=epf)
	slip._lk_payroll = (key, result)
	return result


def _set_row(slip, component: str, amount, parentfield: str):
	if not frappe.db.exists("Salary Component", component):
		frappe.throw(_("Salary Component {0} is missing. Run bench migrate.").format(component))
	# Copy: the lookup is cached, and the cached value must not change.
	data = frappe._dict(get_salary_component_data(component))
	# Our amounts are already worked out from the paid earnings.
	data.depends_on_payment_days = 0
	slip.update_component_row(data, flt(amount), parentfield, remove_if_zero_valued=True)


def apply_deductions(slip):
	result = _result(slip)
	_set_row(slip, EPF_EMPLOYEE, result.epf_employee, "deductions")
	_set_row(slip, APIT, result.apit, "deductions")
	if result.one_off_earnings:
		frappe.msgprint(
			_(
				"This slip has one-off payments of Rs. {0}. APIT on them uses Tax Table No. 03, "
				"which is not automated: add it as an Additional Salary on 'APIT (One-off)'."
			).format(frappe.format_value(result.one_off_earnings, {"fieldtype": "Currency"})),
			title=_("APIT on bonus"),
			indicator="orange",
		)


def apply_employer_contributions(slip):
	result = _result(slip)
	_set_row(slip, EPF_EMPLOYER, result.epf_employer, "employer_contributions")
	_set_row(slip, ETF_EMPLOYER, result.etf_employer, "employer_contributions")
