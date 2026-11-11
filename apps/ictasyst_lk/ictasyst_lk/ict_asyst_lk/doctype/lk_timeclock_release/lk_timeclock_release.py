import hashlib

import frappe
from frappe.model.document import Document


class LKTimeclockRelease(Document):
	def validate(self):
		from packaging.version import InvalidVersion, Version

		try:
			Version(self.version)
		except InvalidVersion:
			frappe.throw("Version must look like 1.2.0")
		if not (self.installer or "").lower().endswith(".exe"):
			frappe.throw("Attach the setup .exe")
		file = frappe.get_doc("File", {"file_url": self.installer})
		if file.is_private:
			frappe.throw("Attach the .exe as a public file, so PCs can download it.")
		content = file.get_content()
		if isinstance(content, str):
			content = content.encode()
		self.sha256 = hashlib.sha256(content).hexdigest()
