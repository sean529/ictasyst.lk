"""Imports a Sampath text statement into ERPNext as Bank Transactions for reconciliation."""

import frappe
from frappe import _

from ictasyst_lk.banking.sampath import StatementFormatError, parse


@frappe.whitelist()
def import_sampath_statement(bank_account: str, file_url: str) -> dict:
	frappe.has_permission("Bank Transaction", "create", throw=True)
	account = frappe.get_doc("Bank Account", bank_account)
	file_doc = frappe.get_doc("File", {"file_url": file_url})
	content = file_doc.get_content()
	if isinstance(content, bytes):
		content = content.decode("utf-8", errors="replace")

	try:
		statement = parse(content)
	except StatementFormatError as e:
		frappe.throw(str(e), title=_("Not a Sampath statement"))

	if statement.account_number and account.bank_account_no:
		if statement.account_number.lstrip("0") != account.bank_account_no.replace(" ", "").lstrip("0"):
			frappe.throw(
				_("This statement is for account {0}, but {1} has account number {2}.").format(
					statement.account_number, bank_account, account.bank_account_no
				)
			)

	currency = frappe.get_cached_value("Account", account.account, "account_currency") if account.account else None
	created = skipped = 0
	for line in statement.lines:
		if frappe.db.exists("Bank Transaction", {"transaction_id": line.transaction_id, "docstatus": ["<", 2]}):
			skipped += 1
			continue
		frappe.get_doc(
			{
				"doctype": "Bank Transaction",
				"date": line.date,
				"bank_account": bank_account,
				"company": account.company,
				"currency": currency,
				"deposit": line.deposit,
				"withdrawal": line.withdrawal,
				"description": line.description,
				"reference_number": line.cheque_no or line.description[:140],
				"transaction_type": line.transaction_type,
				"transaction_id": line.transaction_id,
			}
		).submit()
		created += 1

	return {"created": created, "skipped": skipped, "total": len(statement.lines)}
