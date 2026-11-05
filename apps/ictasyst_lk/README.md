# ictasyst_lk

Frappe app for the ICT Asyst LK site. It adds Sri Lankan payroll to Frappe HR:

- **EPF**: employee 8% (deduction) and employer 12% (employer contribution) of EPF earnings
- **ETF**: employer 3% of EPF earnings
- **APIT**: Tax Table No. 01 on monthly regular taxable earnings, calculated by
  [lk-tax](https://github.com/ShalomHunukumbura/lk-tax), dated by the slip's end date

Which earnings count is set per Salary Component with two checkboxes this app adds:
**LK EPF/ETF Earnings** and **LK One-off Payment (bonus)**.

HR can switch EPF/ETF off per employee on the Employee record (Sri Lanka Payroll
section): untick **EPF/ETF applies** for contract staff, or set **EPF/ETF from** to
start contributions after training months. APIT still applies either way.

Bonuses and other one-off payments are taxed with APIT Tax Table No. 03, which
lk-tax does not cover yet. A slip with a one-off payment shows a warning, and the
APIT on it must be entered as an Additional Salary on the "APIT (One-off)" component.

On install it also creates the salary components and a "Sri Lanka Standard" leave
policy (Annual 14, Casual 7, Sick 7 days). Rates live in `ictasyst_lk/payroll/rules.py`.
