"""Builds the Sampath batch transfer file for a Payroll Entry's salary slips.

Columns follow Sampath's "Batch Transfers Status Inquiry" view (To Account, Amount,
Currency, Tran Remark, Bank Code, Branch Code, Acc Name, Transfer Type). Check them
against the upload template in Sampath online banking before the first live run.
"""

import csv
import io
from dataclasses import dataclass
from datetime import date
from decimal import Decimal

COLUMNS = [
	"To Account",
	"Amount",
	"Currency",
	"Tran Remark",
	"Bank Code",
	"Branch Code",
	"Acc Name",
	"Transfer Type",
]
SAMPATH_BANK_CODE = "7278"


@dataclass(frozen=True)
class Payee:
	employee: str
	account_no: str
	account_name: str
	bank_code: str
	branch_code: str
	amount: Decimal


def remark(end_date: date) -> str:
	"""Same style as past batches: NOV25SAL for November 2025."""
	return end_date.strftime("%b%y").upper() + "SAL"


def problems(payees: list[Payee]) -> list[str]:
	out = []
	for p in payees:
		if not p.account_no:
			out.append(f"{p.employee}: no bank account number")
		if not (p.bank_code.isdigit() and len(p.bank_code) == 4):
			out.append(f"{p.employee}: bank code must be 4 digits (e.g. 7056), got '{p.bank_code}'")
		if p.amount <= 0:
			out.append(f"{p.employee}: net pay is {p.amount}")
	return out


def to_csv(payees: list[Payee], end_date: date) -> str:
	buf = io.StringIO()
	w = csv.writer(buf, lineterminator="\r\n")
	w.writerow(COLUMNS)
	for p in payees:
		# "CEFT (TT)" is what past batches show for other banks; the Sampath-to-Sampath
		# value is a guess until the upload template confirms it.
		transfer_type = "Sampath" if p.bank_code == SAMPATH_BANK_CODE else "CEFT (TT)"
		w.writerow(
			[
				p.account_no,
				f"{p.amount:.2f}",
				"LKR",
				remark(end_date),
				p.bank_code,
				p.branch_code,
				p.account_name,
				transfer_type,
			]
		)
	return buf.getvalue()


def total(payees: list[Payee]) -> Decimal:
	return sum((p.amount for p in payees), Decimal(0))
