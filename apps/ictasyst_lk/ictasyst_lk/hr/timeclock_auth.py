"""Per-PC sign-in for the timeclock agent with the staff member's Microsoft (Entra ID) account.

1. The agent signs the person in with Microsoft (authorization code + PKCE, in their browser)
   and posts the ID token to register_device.
2. The token is checked against the tenant's signing keys (issuer, audience, expiry, tenant).
   The Employee is found by Microsoft object id (lk_entra_id), else by e-mail.
3. A random device secret is returned once and stored only as a hash in LK Timeclock Device.
   The agent sends it as   X-LK-Device: <device name>:<secret>   and every check-in it sends
   is recorded for that Employee only. HR disables the device to cut it off.

Site config:
  lk_entra_tenant_id         tenant id (shared with the staff sync)
  lk_timeclock_client_id     Entra app (client) id the agent signs in with;
                             default: the "office_365" Social Login Key's client id
  lk_sso_domain_map          optional {"ictasyst.com.au": "ictasyst.lk"}: e-mail domains to rewrite
"""

from __future__ import annotations

import hashlib
import hmac
import secrets

DEVICE_HEADER = "X-LK-Device"
DEVICE_DOCTYPE = "LK Timeclock Device"


# ---- pure helpers (tested without Frappe) ----


def hash_secret(secret: str) -> str:
	return hashlib.sha256(secret.encode()).hexdigest()


def new_secret() -> str:
	return secrets.token_urlsafe(32)


def parse_device_header(value: str | None) -> tuple[str, str] | None:
	"""'<device id>:<secret>' -> (id, secret)."""
	if not value or ":" not in value:
		return None
	name, _, secret = value.strip().partition(":")
	return (name, secret) if name and secret else None


def secret_matches(secret: str, stored_hash: str | None) -> bool:
	return bool(stored_hash) and hmac.compare_digest(hash_secret(secret), stored_hash)


def mapped_emails(email: str, domain_map: dict | None) -> list[str]:
	"""The e-mail as given plus its rewritten form (e.g. @ictasyst.com.au -> @ictasyst.lk)."""
	email = (email or "").strip().lower()
	if "@" not in email:
		return []
	out = [email]
	local, _, domain = email.partition("@")
	for src, dst in (domain_map or {}).items():
		if domain == str(src).lower().lstrip("@"):
			out.append(f"{local}@{str(dst).lower().lstrip('@')}")
	return out


def claims_email(claims: dict) -> str:
	for key in ("email", "preferred_username", "upn"):
		value = (claims.get(key) or "").strip().lower()
		if "@" in value:
			return value
	return ""


def check_claims(claims: dict, tenant: str, client_id: str) -> None:
	"""Raise ValueError unless the token is for our app and tenant. Signature and expiry are
	checked by PyJWT before this."""
	if claims.get("tid") != tenant:
		raise ValueError("token is from another Microsoft tenant")
	if claims.get("aud") != client_id:
		raise ValueError("token is for another app")
	if claims.get("iss") != f"https://login.microsoftonline.com/{tenant}/v2.0":
		raise ValueError("unexpected token issuer")


# ---- ERPNext ----


def _settings():
	import frappe

	tenant = frappe.conf.get("lk_entra_tenant_id")
	client_id = frappe.conf.get("lk_timeclock_client_id")
	if not client_id and frappe.db.exists("Social Login Key", "office_365"):
		client_id = frappe.db.get_value("Social Login Key", "office_365", "client_id")
	if not tenant or not client_id:
		frappe.throw("Microsoft sign-in for the timeclock is not set up (lk_entra_tenant_id / client id).")
	return tenant, client_id


def _verify_id_token(id_token: str) -> dict:
	import jwt

	tenant, client_id = _settings()
	keys = jwt.PyJWKClient(f"https://login.microsoftonline.com/{tenant}/discovery/v2.0/keys", cache_keys=True)
	key = keys.get_signing_key_from_jwt(id_token)
	claims = jwt.decode(
		id_token,
		key.key,
		algorithms=["RS256"],
		audience=client_id,
		issuer=f"https://login.microsoftonline.com/{tenant}/v2.0",
		options={"require": ["exp", "iat", "aud", "iss", "tid"]},
		leeway=120,
	)
	check_claims(claims, tenant, client_id)
	return claims


def _employee_for(claims: dict) -> str | None:
	import frappe

	oid = claims.get("oid")
	if oid:
		emp = frappe.db.get_value("Employee", {"lk_entra_id": oid, "status": "Active"})
		if emp:
			return emp
	emails = mapped_emails(claims_email(claims), frappe.conf.get("lk_sso_domain_map"))
	for field in ("company_email", "user_id", "personal_email"):
		for email in emails:
			emp = frappe.db.get_value("Employee", {field: email, "status": "Active"})
			if emp:
				return emp
	return None


def register_device(id_token=None, device_name=None, windows_user=None):
	"""Sign-in from the agent. Returns the device id and secret (shown once)."""
	import frappe
	from frappe.utils import now_datetime

	if not id_token:
		frappe.throw("id_token is required")
	try:
		claims = _verify_id_token(id_token)
	except Exception as e:  # any signature, expiry or claim problem
		frappe.log_error("Timeclock sign-in refused", str(e))
		frappe.throw("Microsoft sign-in could not be verified.", frappe.AuthenticationError)

	employee = _employee_for(claims)
	email = claims_email(claims)
	if not employee:
		frappe.throw(f"No active Employee record for {email}. Ask HR to add you.", frappe.DoesNotExistError)

	secret = new_secret()
	doc = frappe.get_doc(
		{
			"doctype": DEVICE_DOCTYPE,
			"employee": employee,
			"email": email,
			"device_name": str(device_name or "")[:140],
			"windows_user": str(windows_user or "")[:140],
			"token_hash": hash_secret(secret),
			"registered_on": now_datetime(),
		}
	).insert(ignore_permissions=True)
	frappe.db.commit()
	name = frappe.db.get_value("Employee", employee, "employee_name")
	return {"device": doc.name, "secret": secret, "employee": employee, "employee_name": name, "email": email}


def device_employee() -> str | None:
	"""The Employee behind the X-LK-Device header, or None if there is no header.
	Throws if the header is there but wrong or the device is disabled."""
	import frappe
	from frappe.utils import now_datetime

	header = frappe.get_request_header(DEVICE_HEADER)
	if not header:
		return None
	parsed = parse_device_header(header)
	row = frappe.db.get_value(
		DEVICE_DOCTYPE, parsed[0], ["employee", "token_hash", "disabled"], as_dict=True
	) if parsed else None
	if not row or row.disabled or not secret_matches(parsed[1], row.token_hash):
		frappe.throw("This PC is not signed in, or HR has disabled it. Sign in again.", frappe.AuthenticationError)
	values = {"last_seen": now_datetime()}
	version = frappe.get_request_header("X-LK-Agent-Version")
	if version:
		values["agent_version"] = str(version)[:20]
	frappe.db.set_value(DEVICE_DOCTYPE, parsed[0], values, update_modified=False)
	return row.employee


try:  # whitelist only inside Frappe; tests import the pure helpers
	import frappe as _frappe

	from frappe.rate_limiter import rate_limit as _rate_limit

	register_device = _frappe.whitelist(allow_guest=True, methods=["POST"])(
		_rate_limit(limit=30, seconds=3600)(register_device)
	)
except ImportError:
	pass
