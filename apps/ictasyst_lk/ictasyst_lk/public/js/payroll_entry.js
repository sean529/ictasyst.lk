// "Sampath Salary File": downloads the batch transfer CSV for this payroll's submitted slips.
frappe.ui.form.on("Payroll Entry", {
	refresh(frm) {
		if (frm.doc.docstatus !== 1) return;
		frm.add_custom_button(__("Sampath Salary File"), () => {
			window.open(
				"/api/method/ictasyst_lk.banking.salary_batch_api.download?payroll_entry=" +
					encodeURIComponent(frm.doc.name)
			);
		}, __("Bank"));
	},
});
