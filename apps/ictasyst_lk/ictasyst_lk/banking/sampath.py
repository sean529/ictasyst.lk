"""Parser for Sampath Bank's fixed-width text statement ("Fullstatement_*.txt").

No Frappe dependency, so it can be unit tested. Column positions are read from the
statement's own header line, so small layout shifts between exports still parse.
"""

import hashlib
import re
from dataclasses import dataclass
from datetime import date, datetime
from decimal import Decimal

ACCOUNT_RE = re.compile(r"Statement of Account Number\s*:\s*(\S+)")
ROW_RE = re.compile(r"^(\d{2}/\d{2}/\d{4})\s")
AMOUNT_RE = re.compile(r"\d{1,3}(?:,\d{3})*\.\d{2}")


class StatementFormatError(ValueError):
	pass


@dataclass(frozen=True)
class Line:
	date: date
	withdrawal: Decimal
	deposit: Decimal
	cheque_no: str
	transaction_type: str
	description: str
	transaction_id: str


@dataclass(frozen=True)
class Statement:
	account_number: str | None
	lines: list[Line]


def parse(text: str) -> Statement:
	rows = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
	account = next((m.group(1) for r in rows if (m := ACCOUNT_RE.search(r))), None)

	header = next((r for r in rows if "Txn Date" in r and "Debit" in r and "Credit" in r), None)
	if header is None:
		raise StatementFormatError("No 'Txn Date / Debit / Credit' header found. Is this a Sampath statement?")
	debit_end = header.index("Debit") + len("Debit")
	credit_end = header.index("Credit") + len("Credit")
	split_at = (debit_end + credit_end) // 2
	cheque_start = header.index("Cheque No") if "Cheque No" in header else credit_end
	type_start = header.index("Transaction Type") if "Transaction Type" in header else cheque_start

	lines, seen = [], {}
	for row in rows:
		if not ROW_RE.match(row):
			continue
		txn_date = datetime.strptime(row[:10], "%d/%m/%Y").date()
		debit = credit = Decimal(0)
		for m in AMOUNT_RE.finditer(row[: cheque_start + 1]):
			value = Decimal(m.group().replace(",", ""))
			if m.end() <= split_at:
				debit += value
			else:
				credit += value
		if not (debit or credit):
			raise StatementFormatError(f"No amount found on line: {row.strip()}")
		cheque = row[cheque_start:type_start].strip()
		rest = row[type_start:].strip()
		parts = re.split(r"\s{2,}", rest, maxsplit=1)
		txn_type = parts[0].strip()
		description = parts[1].strip() if len(parts) > 1 else ""

		key = "|".join([account or "", row[:10], str(debit), str(credit), cheque, txn_type, description])
		seen[key] = seen.get(key, 0) + 1  # two identical lines on one day stay distinct
		txn_id = "SAMPATH-" + hashlib.sha1(f"{key}|{seen[key]}".encode()).hexdigest()[:20]
		lines.append(Line(txn_date, debit, credit, cheque, txn_type, description, txn_id))

	if not lines:
		raise StatementFormatError("The statement has no transaction lines.")
	return Statement(account, lines)
