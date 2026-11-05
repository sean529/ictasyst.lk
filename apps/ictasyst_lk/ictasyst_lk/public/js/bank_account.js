// Adds "Import Sampath Statement" to Bank Account. Upload the .txt statement
// from Sampath online banking; lines already imported are skipped.
frappe.ui.form.on("Bank Account", {
	refresh(frm) {
		if (frm.is_new() || !frm.doc.is_company_account) return;
		frm.add_custom_button(__("Import Sampath Statement"), () => {
			new frappe.ui.FileUploader({
				doctype: frm.doctype,
				docname: frm.doc.name,
				allow_multiple: false,
				restrictions: { allowed_file_types: [".txt"] },
				on_success(file) {
					frappe.call({
						method: "ictasyst_lk.banking.importer.import_sampath_statement",
						args: { bank_account: frm.doc.name, file_url: file.file_url },
						freeze: true,
						freeze_message: __("Importing statement..."),
						callback(r) {
							const m = r.message;
							frappe.msgprint(
								__("{0} transactions added, {1} already imported. Reconcile them in Bank Reconciliation Tool.", [m.created, m.skipped])
							);
						},
					});
				},
			});
		});
	},
});
