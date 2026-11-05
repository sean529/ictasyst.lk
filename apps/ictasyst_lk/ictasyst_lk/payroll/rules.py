"""Sri Lankan payroll rules, with no Frappe dependency so they can be unit tested.

EPF (Employees' Provident Fund Act No. 15 of 1958): employee 8%, employer 12%
of total earnings. ETF (Employees' Trust Fund Act No. 46 of 1980): employer 3%.
APIT Tax Table No. 01 comes from lk-tax, which is checked against every row of
the IRD's official table.
"""

from dataclasses import dataclass
from datetime import date
from decimal import ROUND_HALF_UP, Decimal

import lk_tax

EPF_EMPLOYEE_RATE = Decimal("0.08")
EPF_EMPLOYER_RATE = Decimal("0.12")
ETF_EMPLOYER_RATE = Decimal("0.03")

CENT = Decimal("0.01")


def _money(value) -> Decimal:
	return Decimal(str(value or 0)).quantize(CENT, rounding=ROUND_HALF_UP)


@dataclass(frozen=True)
class Earning:
	amount: Decimal
	epf_applicable: bool = False
	tax_applicable: bool = True
	one_off: bool = False


@dataclass(frozen=True)
class PayrollResult:
	epf_earnings: Decimal
	apit_regular_earnings: Decimal
	one_off_earnings: Decimal
	epf_employee: Decimal
	epf_employer: Decimal
	etf_employer: Decimal
	apit: Decimal


def epf_applies(pay_date: date | str, enabled: bool = True, start: date | str | None = None) -> bool:
	"""EPF/ETF is off for an employee HR has opted out (e.g. contract staff), and
	until their start date (e.g. after training months), judged by the pay date."""
	if not enabled:
		return False
	if start:
		return str(pay_date)[:10] >= str(start)[:10]
	return True


def calculate(earnings: list[Earning], pay_date: date | str, epf: bool = True) -> PayrollResult:
	epf_base = sum((_money(e.amount) for e in earnings if e.epf_applicable), Decimal(0)) if epf else Decimal(0)
	regular = sum(
		(_money(e.amount) for e in earnings if e.tax_applicable and not e.one_off), Decimal(0)
	)
	one_off = sum((_money(e.amount) for e in earnings if e.tax_applicable and e.one_off), Decimal(0))

	return PayrollResult(
		epf_earnings=epf_base,
		apit_regular_earnings=regular,
		one_off_earnings=one_off,
		epf_employee=_money(epf_base * EPF_EMPLOYEE_RATE),
		epf_employer=_money(epf_base * EPF_EMPLOYER_RATE),
		etf_employer=_money(epf_base * ETF_EMPLOYER_RATE),
		apit=_money(lk_tax.apit_monthly(regular, on=pay_date).tax),
	)
