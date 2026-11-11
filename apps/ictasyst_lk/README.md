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

## Sampath Bank

- **Statement import:** on a company Bank Account, click **Import Sampath Statement**
  and upload the `.txt` statement from Sampath online banking. Lines become Bank
  Transactions for the Bank Reconciliation Tool; re-uploading skips lines already in.
  Export a full date range, not only "Last 10 Transactions".
- **Salary file:** on a submitted Payroll Entry, **Bank > Sampath Salary File** downloads
  a CSV of net pay per employee (columns as in Sampath's batch transfer view, remark
  like `DEC26SAL`). Fill each employee's Bank Code, account number and name on the
  Employee record first. Check the columns against Sampath's upload template before
  the first live run.

## Sales and HR set-up

Also created on install:

- Print formats **ICT Asyst LK Invoice** and **ICT Asyst LK Quotation** (marked
  "Not registered for VAT", with the default company bank account for payment)
- Email template **LK Payment Reminder** and a daily job that emails overdue invoices
  when the Company's **Send overdue reminders** box is ticked (off by default)
- Onboarding and offboarding templates with Sri Lankan steps (NIC, EPF number,
  bank code, gratuity check, certificate of service)

## Timeclock (Windows sign-in / idle tracking)

Role **LK Timeclock Agent** and the endpoint
`/api/method/ictasyst_lk.hr.timeclock_api.log_events`, which the Windows agent in
`agents/windows-timeclock` uses to create Employee Checkins, plus `log_usage` for daily app and
website totals (DocType **LK Daily Activity**, deleted after `lk_activity_retention_days`, default 365).
Also the Shift Type **Flexible 8 hours** (any 8 hours a day) with an editable **Unpaid lunch break
(minutes)** field, default 60, applied to Attendance working hours.
Set-up steps are in that folder's README. PCs sign in per person with Microsoft
(`timeclock_auth.register_device`, DocType **LK Timeclock Device**; HR can disable a PC), and pick up new
agent versions published as **LK Timeclock Release** (`timeclock_api.latest_release`).
