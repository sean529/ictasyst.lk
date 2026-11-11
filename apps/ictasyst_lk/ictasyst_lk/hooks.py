app_name = "ictasyst_lk"
app_title = "ICT Asyst LK"
app_publisher = "ICT Asyst LK"
app_description = "Sri Lanka payroll (EPF, ETF, APIT) and set-up for ICT Asyst LK"
app_email = "admin@ictasyst.lk"
app_license = "mit"

required_apps = ["frappe", "erpnext", "hrms"]

after_install = "ictasyst_lk.setup.install.after_install"
after_migrate = "ictasyst_lk.setup.install.after_migrate"

# Frappe HR exposes these salary slip steps for country-specific rules.
# They apply when the company's country is Sri Lanka.
regional_overrides = {
	"Sri Lanka": {
		"hrms.payroll.doctype.salary_slip.salary_slip.apply_regional_deductions": "ictasyst_lk.payroll.salary_slip.apply_deductions",
		"hrms.payroll.doctype.salary_slip.salary_slip.apply_regional_employer_contributions": "ictasyst_lk.payroll.salary_slip.apply_employer_contributions",
	}
}

doc_events = {
	"Attendance": {"validate": "ictasyst_lk.hr.timeclock_api.attendance_lunch"},
}

doctype_js = {
	"Bank Account": "public/js/bank_account.js",
	"Payroll Entry": "public/js/payroll_entry.js",
}

scheduler_events = {
	"daily": [
		"ictasyst_lk.sales.reminders.send_overdue_reminders",
		"ictasyst_lk.hr.entra_sync.run",
		"ictasyst_lk.hr.timeclock_api.delete_old_activity",
	],
	"weekly": ["ictasyst_lk.hr.entra_sync.weekly_hr_list"],
}
