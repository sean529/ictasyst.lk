from ictasyst_lk.hr.entra_sync import employee_values, staff_users

USERS = [
	{"id": "1", "mail": "Dylan@CodexLK.com", "givenName": "Dylan", "surname": "Perera", "jobTitle": "HR Manager",
	 "department": "Admin", "mobilePhone": "+94 77 000 0000", "employeeHireDate": "2025-03-01T00:00:00Z"},
	{"id": "2", "mail": None, "userPrincipalName": "sam@codexlk.com", "displayName": "Sam Silva",
	 "createdDateTime": "2026-01-15T08:00:00Z"},
	{"id": "3", "mail": "someone@ictasyst.com.au"},
	{"id": "4", "mail": "guest@gmail.com", "userPrincipalName": "guest_gmail.com#EXT#@codexlk.com"},
	{"id": "5", "mail": "x@notcodexlk.com"},
]


def test_staff_users_only_staff_domain():
	assert [u["id"] for u in staff_users(USERS, ["codexlk.com"])] == ["1", "2"]


def test_employee_values_from_graph():
	v = employee_values(USERS[0])
	assert v["first_name"] == "Dylan" and v["last_name"] == "Perera"
	assert v["company_email"] == "dylan@codexlk.com"
	assert v["designation"] == "HR Manager" and v["date_of_joining"] == "2025-03-01"


def test_employee_values_falls_back_to_display_name():
	v = employee_values(USERS[1])
	assert (v["first_name"], v["last_name"]) == ("Sam", "Silva")
	assert v["company_email"] == "sam@codexlk.com" and v["date_of_joining"] == "2026-01-15"
