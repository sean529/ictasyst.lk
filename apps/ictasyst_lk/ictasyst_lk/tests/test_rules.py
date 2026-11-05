"""Run with: python -m pytest apps/ictasyst_lk/ictasyst_lk/tests (needs lk-tax, not Frappe)."""

from decimal import Decimal

from ictasyst_lk.payroll.rules import Earning, calculate, epf_applies

D = Decimal


def test_epf_etf_on_epf_earnings_only():
	r = calculate(
		[
			Earning(D("100000"), epf_applicable=True),
			Earning(D("20000"), epf_applicable=True),
			Earning(D("15000")),  # transport: not EPF earnings
		],
		"2026-11-30",
	)
	assert r.epf_earnings == D("120000.00")
	assert r.epf_employee == D("9600.00")
	assert r.epf_employer == D("14400.00")
	assert r.etf_employer == D("3600.00")


def test_apit_table_01_matches_ird_example():
	# lk-tax README / IRD Table 01 from 1 Apr 2025: Rs. 350,000 a month -> Rs. 32,500.
	r = calculate([Earning(D("350000"), epf_applicable=True)], "2026-11-30")
	assert r.apit == D("32500.00")


def test_no_apit_up_to_monthly_relief():
	r = calculate([Earning(D("150000"), epf_applicable=True)], "2026-11-30")
	assert r.apit == D("0.00")


def test_apit_before_april_2025_uses_old_table():
	r = calculate([Earning(D("350000"))], "2025-03-31")
	assert r.apit == D("52500.00")


def test_bonus_left_out_of_table_01():
	r = calculate(
		[Earning(D("200000"), epf_applicable=True), Earning(D("100000"), one_off=True)],
		"2026-12-31",
	)
	assert r.apit_regular_earnings == D("200000.00")
	assert r.one_off_earnings == D("100000.00")
	assert r.epf_earnings == D("200000.00")
	# 6% x 200,000 - 9,000 = 3,000 (Table 01 band 150,000 to 233,333)
	assert r.apit == D("3000.00")


def test_non_taxable_earning_ignored_for_apit():
	r = calculate([Earning(D("200000")), Earning(D("50000"), tax_applicable=False)], "2026-11-30")
	assert r.apit_regular_earnings == D("200000.00")


def test_epf_off_for_opted_out_employee_keeps_apit():
	r = calculate([Earning(D("350000"), epf_applicable=True)], "2026-11-30", epf=False)
	assert (r.epf_employee, r.epf_employer, r.etf_employer) == (D("0"), D("0"), D("0"))
	assert r.apit == D("32500.00")


def test_epf_starts_after_training():
	assert not epf_applies("2026-12-31", True, "2027-01-01")
	assert epf_applies("2027-01-31", True, "2027-01-01")
	assert epf_applies("2027-01-31", True, None)
	assert not epf_applies("2027-01-31", False, None)
