from datetime import date
from decimal import Decimal
from pathlib import Path

import pytest

from ictasyst_lk.banking.sampath import StatementFormatError, parse

FIXTURE = Path(__file__).parent / "fixtures" / "sampath_statement.txt"


def test_parses_sampath_layout():
	s = parse(FIXTURE.read_text())
	assert s.account_number == "000000001234"
	assert len(s.lines) == 6
	first = s.lines[0]
	assert first.date == date(2026, 11, 3)
	assert (first.deposit, first.withdrawal) == (Decimal("125000.00"), Decimal(0))
	assert first.transaction_type == "Transfer"
	assert first.description == "Inv 0001 from Example Client"


def test_debit_and_multiword_type():
	fee = parse(FIXTURE.read_text()).lines[1]
	assert (fee.withdrawal, fee.deposit) == (Decimal("1500.00"), Decimal(0))
	assert fee.transaction_type == "Service Charge"


def test_cheque_number():
	chq = parse(FIXTURE.read_text()).lines[2]
	assert chq.cheque_no == "000123"
	assert chq.withdrawal == Decimal("250000.00")


def test_identical_lines_get_distinct_stable_ids():
	a = parse(FIXTURE.read_text())
	b = parse(FIXTURE.read_text())
	assert a.lines[3].transaction_id != a.lines[4].transaction_id
	assert [l.transaction_id for l in a.lines] == [l.transaction_id for l in b.lines]


def test_rejects_other_files():
	with pytest.raises(StatementFormatError):
		parse("hello\nworld")
