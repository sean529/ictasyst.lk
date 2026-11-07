"""Daily copy of @codexlk.com staff from Microsoft Entra into ERPNext Employees.

Read-only on the Microsoft side: it uses the Graph permission User.Read.All
(application) with the same Entra app as the "Office 365" Social Login Key.

Site config (bench set-config):
  lk_entra_tenant_id      Entra tenant id (required)
  lk_entra_domains        e-mail domains that count as staff, default ["codexlk.com"]
  lk_entra_create_logins  1 = give each employee a self-service login (default 1)

People disabled or removed in Microsoft are flagged for HR, never set to Left.
"""

from __future__ import annotations

import datetime as dt

DEFAULT_DOMAINS = ("codexlk.com",)
PLACEHOLDER_GENDER = "Prefer not to say"
PLACEHOLDER_BIRTH_DATE = "2000-01-01"
SELF_SERVICE_ROLE = "Employee Self Service"
GRAPH_USERS = (
	"https://graph.microsoft.com/v1.0/users?$top=999&$select="
	"id,displayName,givenName,surname,mail,userPrincipalName,jobTitle,department,"
	"mobilePhone,accountEnabled,employeeHireDate,createdDateTime"
)


# ---- pure helpers (tested without Frappe) ----


def user_email(user: dict) -> str:
	return (user.get("mail") or user.get("userPrincipalName") or "").strip().lower()


def staff_users(users: list[dict], domains=DEFAULT_DOMAINS) -> list[dict]:
	"""Users whose e-mail is on one of the staff domains (guests and other domains left out)."""
	suffixes = tuple("@" + d.lower().lstrip("@") for d in domains)
	return [u for u in users if user_email(u).endswith(suffixes) and "#ext#" not in user_email(u)]


def employee_values(user: dict) -> dict:
	"""Employee fields Microsoft is the source of truth for."""
	first = (user.get("givenName") or "").strip()
	last = (user.get("surname") or "").strip()
	if not first:
		name = (user.get("displayName") or user_email(user).split("@")[0]).strip()
		first, _, rest = name.partition(" ")
		last = last or rest.strip()
	joined = user.get("employeeHireDate") or user.get("createdDateTime") or ""
	return {
		"first_name": first,
		"last_name": last,
		"company_email": user_email(user),
		"designation": (user.get("jobTitle") or "").strip(),
		"department": (user.get("department") or "").strip(),
		"cell_number": (user.get("mobilePhone") or "").strip(),
		"date_of_joining": joined[:10] or dt.date.today().isoformat(),
	}


# ---- Microsoft Graph ----


def get_token(tenant_id: str, client_id: str, client_secret: str) -> str:
	import requests

	r = requests.post(
		f"https://login.microsoftonline.com/{tenant_id}/oauth2/v2.0/token",
		data={
			"grant_type": "client_credentials",
			"client_id": client_id,
			"client_secret": client_secret,
			"scope": "https://graph.microsoft.com/.default",
		},
		timeout=30,
	)
	r.raise_for_status()
	return r.json()["access_token"]


def fetch_users(token: str) -> list[dict]:
	import requests

	users, url = [], GRAPH_USERS
	while url:
		r = requests.get(url, headers={"Authorization": f"Bearer {token}"}, timeout=60)
		r.raise_for_status()
		body = r.json()
		users += body.get("value", [])
		url = body.get("@odata.nextLink")
	return users


# ---- ERPNext ----


def _settings():
	import frappe

	conf = frappe.conf
	tenant = conf.get("lk_entra_tenant_id")
	if not tenant:
		return None
	key = frappe.get_doc("Social Login Key", "office_365")
	return {
		"tenant": tenant,
		"client_id": key.client_id,
		"client_secret": key.get_password("client_secret"),
		"domains": conf.get("lk_entra_domains") or list(DEFAULT_DOMAINS),
		"logins": bool(int(conf.get("lk_entra_create_logins", 1))),
	}


def _company() -> str:
	import frappe

	return frappe.defaults.get_global_default("company") or frappe.get_all("Company", pluck="name", limit=1)[0]


def _ensure_designation(name: str) -> str | None:
	import frappe

	if not name:
		return None
	if not frappe.db.exists("Designation", name):
		frappe.get_doc({"doctype": "Designation", "designation_name": name}).insert(ignore_permissions=True)
	return name


def _ensure_department(name: str, company: str) -> str | None:
	import frappe

	if not name:
		return None
	existing = frappe.db.get_value("Department", {"department_name": name, "company": company})
	if existing:
		return existing
	return (
		frappe.get_doc({"doctype": "Department", "department_name": name, "company": company})
		.insert(ignore_permissions=True)
		.name
	)


def _ensure_login(emp, values: dict) -> None:
	"""Link (or create) the ERPNext user that Microsoft sign-in matches by e-mail."""
	import frappe

	email = values["company_email"]
	if not frappe.db.exists("User", email):
		user = frappe.get_doc(
			{
				"doctype": "User",
				"email": email,
				"first_name": values["first_name"],
				"last_name": values["last_name"],
				"send_welcome_email": 0,
				# Frappe HR's limited user type: own payslips, leave, expense claims.
				"user_type": SELF_SERVICE_ROLE,
			}
		)
		user.flags.no_welcome_mail = True
		user.insert(ignore_permissions=True)
	if emp.user_id != email:
		emp.user_id = email


def sync_employee(user: dict, company: str, logins: bool) -> str:
	"""Create or update one Employee. Returns 'created', 'updated' or 'flagged'."""
	import frappe

	values = employee_values(user)
	name = frappe.db.get_value("Employee", {"lk_entra_id": user["id"]}) or frappe.db.get_value(
		"Employee", {"company_email": values["company_email"]}
	)
	enabled = bool(user.get("accountEnabled", True))

	if not name and not enabled:
		return "skipped"

	if name:
		emp = frappe.get_doc("Employee", name)
		result = "updated"
	else:
		emp = frappe.new_doc("Employee")
		emp.update(
			{
				"company": company,
				"status": "Active",
				"gender": PLACEHOLDER_GENDER,
				"date_of_birth": PLACEHOLDER_BIRTH_DATE,
				"date_of_joining": values["date_of_joining"],
				"lk_details_missing": 1,
			}
		)
		result = "created"

	emp.lk_entra_id = user["id"]
	emp.lk_entra_disabled = 0 if enabled else 1
	for field in ("first_name", "last_name", "company_email", "cell_number"):
		if values[field]:
			emp.set(field, values[field])
	if d := _ensure_designation(values["designation"]):
		emp.designation = d
	if d := _ensure_department(values["department"], emp.company or company):
		emp.department = d
	if logins and enabled and emp.status == "Active":
		_ensure_login(emp, values)

	emp.flags.ignore_permissions = True
	emp.save()
	return "flagged" if not enabled else result


def run() -> dict | None:
	"""Daily job. Does nothing until lk_entra_tenant_id is set."""
	import frappe

	s = _settings()
	if not s:
		return None
	users = fetch_users(get_token(s["tenant"], s["client_id"], s["client_secret"]))
	staff = staff_users(users, s["domains"])
	seen = {u["id"] for u in staff}
	company = _company()
	counts: dict[str, int] = {}
	for user in staff:
		try:
			r = sync_employee(user, company, s["logins"])
			frappe.db.commit()
		except Exception:
			frappe.db.rollback()
			frappe.log_error(title=f"Entra sync failed for {user_email(user)}")
			r = "failed"
		counts[r] = counts.get(r, 0) + 1

	# Deleted in Microsoft: flag for HR, never change status.
	for name in frappe.get_all(
		"Employee",
		filters={"lk_entra_id": ["is", "set"], "status": "Active", "lk_entra_disabled": 0},
		fields=["name", "lk_entra_id"],
	):
		if name.lk_entra_id not in seen:
			frappe.db.set_value("Employee", name.name, "lk_entra_disabled", 1)
			counts["flagged"] = counts.get("flagged", 0) + 1
	frappe.db.commit()
	return counts


def weekly_hr_list() -> None:
	"""Weekly e-mail to HR Managers: employees with placeholder details or disabled in Microsoft."""
	import frappe

	rows = frappe.get_all(
		"Employee",
		filters={"status": "Active"},
		or_filters={"lk_details_missing": 1, "lk_entra_disabled": 1},
		fields=["name", "employee_name", "lk_details_missing", "lk_entra_disabled"],
		order_by="employee_name",
	)
	if not rows:
		return
	recipients = [
		u
		for u in frappe.get_all("Has Role", filters={"role": "HR Manager", "parenttype": "User"}, pluck="parent")
		if u not in ("Administrator", "Guest") and frappe.db.get_value("User", u, "enabled")
	]
	if not recipients:
		return
	lines = "".join(
		f"<li>{frappe.utils.escape_html(r.employee_name)} ({r.name}): "
		+ ", ".join(
			t
			for t, on in (
				("gender and date of birth to fill in", r.lk_details_missing),
				("disabled or removed in Microsoft, check if they have left", r.lk_entra_disabled),
			)
			if on
		)
		+ "</li>"
		for r in rows
	)
	frappe.sendmail(
		recipients=sorted(set(recipients)),
		subject="Employees that need HR attention",
		message=f"<p>These employee records need checking in ERPNext:</p><ul>{lines}</ul>"
		"<p>Untick <b>Details missing</b> on the Employee once the real details are in.</p>",
	)


def sync_now():
	"""Run the sync from bench console or execute: ictasyst_lk.hr.entra_sync.sync_now"""
	import frappe

	frappe.only_for("System Manager")
	return run()
