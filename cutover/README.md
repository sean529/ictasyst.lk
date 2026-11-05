# Cut-over on 1 December 2026

Everything goes in as at **30 November 2026 close**, so December is the first month
run fully in ERPNext. Each step uses ERPNext's own import tools; the CSVs here are
templates with one example row (replace it).

Do the steps in order, on the live site, after the setup wizard.

| # | What | Tool in ERPNext | Template |
| --- | --- | --- | --- |
| 1 | Customers and suppliers | Data Import, doctype Customer / Supplier | export a blank template from Data Import |
| 2 | Employees, with bank and EPF/ETF settings | Data Import, doctype Employee | `employees.csv` |
| 3 | Open (unpaid) customer invoices | Opening Invoice Creation Tool, type Sales | `open_sales_invoices.csv` |
| 4 | Unpaid supplier bills, if any | Opening Invoice Creation Tool, type Purchase | same columns |
| 5 | Opening balances (bank, cash, loans, capital) | Journal Entry, Is Opening = Yes, dated 30 Nov 2026 | `opening_balances.csv` |
| 6 | Leave balances left for December | Data Import, doctype Leave Allocation (submit after import) | `leave_balances.csv` |
| 7 | 2027 leave | Leave Policy Assignment, policy Sri Lanka Standard, leave period 1 Jan to 31 Dec 2027 | none |

Checks after the cut-over:

- Accounts Receivable report total = the open invoices total on your old records.
- Sampath bank account balance in ERPNext = the 30 Nov 2026 statement closing balance.
- Trial balance at 30 Nov 2026 matches your old books.
- Leave Balance report shows each person's carried-over days.

APIT Table 01 is worked out month by month, so no year-to-date payroll history is
needed for December's payroll. Keep the old payslips for April to November 2026 for
the year-end APIT return.

Do not import the opening invoices as normal Sales Invoices: that would count the
income twice. Opening Invoice Creation Tool posts them against a temporary opening
account instead.
