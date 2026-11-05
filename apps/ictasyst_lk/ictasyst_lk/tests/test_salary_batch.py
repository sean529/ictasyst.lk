import csv
import io
from datetime import date
from decimal import Decimal

from ictasyst_lk.banking.salary_batch import COLUMNS, Payee, problems, remark, to_csv, total

P = [
	Payee("EMP-1", "1000000001", "A Perera", "7056", "", Decimal("42760.00")),
	Payee("EMP-2", "2000000002", "B Silva", "7278", "001", Decimal("121000.00")),
]


def test_remark_matches_past_batches():
	assert remark(date(2025, 11, 30)) == "NOV25SAL"


def test_csv_rows():
	rows = list(csv.reader(io.StringIO(to_csv(P, date(2026, 12, 31)))))
	assert rows[0] == COLUMNS
	assert rows[1] == ["1000000001", "42760.00", "LKR", "DEC26SAL", "7056", "", "A Perera", "CEFT (TT)"]
	assert rows[2][-1] == "Sampath"
	assert total(P) == Decimal("163760.00")


def test_problems_found():
	bad = [Payee("EMP-3", "", "C", "56", "", Decimal(0))]
	assert len(problems(bad)) == 3
	assert problems(P) == []
