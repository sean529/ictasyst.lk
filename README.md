# ICT Asyst LK platform

HR, Sales and Accounts for the Sri Lankan business (ictasyst.lk), built on
open-source [ERPNext](https://github.com/frappe/erpnext) v16 and
[Frappe HR](https://github.com/frappe/hrms), with the
[ERPNext Sri Lankan Localisation](https://github.com/Techincglobal/ERPNext-Srilankan-Localisation)
app for the chart of accounts, VAT/SSCL/WHT templates and tax invoice format.

Scoping and the open-source comparison: [scoping doc](https://claude.ai/artifact/XYf3h4MAvEahDE6Zc2KQhP).

## Ground rules

- **Fully separate from the ICT Asyst PSA** (the Australian business, ictasyst.com.au).
  No shared database, logins, API links or credentials. The VM sits on the same
  VLAN, so its firewall blocks the PSA hosts (`BLOCKED_HOSTS`).
- Company: LKR only, not registered for VAT or SSCL (as of Nov 2026), 8 staff, Sampath Bank.
- Cut-over date: **1 December 2026** (opening balances, open invoices, leave balances).
- Tax rates are stored as dated settings, never hard-coded, and checked by an accountant before go-live.

## What is in this repo

| Path | What it does |
| --- | --- |
| `deploy/apps.json` | Apps baked into the image: ERPNext, Frappe HR, Sri Lanka localisation (all `version-16`) |
| `deploy/ictasyst-lk.env.example` | Settings: passwords, site name, port, firewall networks, backup schedule |
| `deploy/scripts/00-prepare-vm.sh` | Fresh Ubuntu VM: installs Docker, iptables firewall (LK-INPUT + DOCKER-USER, saved) |
| `deploy/scripts/10-build-image.sh` | Builds the image with [frappe_docker](https://github.com/frappe/frappe_docker) (pinned commit) |
| `deploy/scripts/20-start.sh` | Starts MariaDB, Redis, ERPNext, workers, scheduler and 6-hourly backups |
| `deploy/Containerfile` | Adds the `ictasyst_lk` app to the image |
| `deploy/scripts/30-create-site.sh` | Creates the site and installs all four apps |
| `apps/ictasyst_lk/` | Our payroll app: EPF 8%/12%, ETF 3%, APIT Table 01 via [lk-tax](https://github.com/ShalomHunukumbura/lk-tax), salary components, Sri Lanka leave policy ([details](apps/ictasyst_lk/README.md)) |

Payroll rule tests run without Frappe:

```bash
pip install lk-tax==0.1.0 pytest
cd apps/ictasyst_lk && python -m pytest ictasyst_lk/tests
```

Cut-over steps and import templates for 1 December 2026: [cutover/](cutover/README.md).

Sampath Bank files are uploaded by hand: the statement on the Bank Account
(**Import Sampath Statement**), and the salary file downloaded from a Payroll Entry
(**Bank > Sampath Salary File**) and uploaded to Sampath online banking.

## Install on the VM

Suggested size: 4 vCPU, 8 GB RAM, 80 GB disk, Ubuntu 24.04 LTS.

```bash
git clone https://github.com/sean529/ictasyst.lk && cd ictasyst.lk
cp deploy/ictasyst-lk.env.example deploy/ictasyst-lk.env
nano deploy/ictasyst-lk.env          # passwords, networks, PSA host IPs in BLOCKED_HOSTS
sudo deploy/scripts/00-prepare-vm.sh
sudo deploy/scripts/10-build-image.sh
sudo deploy/scripts/20-start.sh
sudo deploy/scripts/30-create-site.sh
```

Then open `http://<vm-address>:8080`, log in as Administrator and run the setup
wizard: country Sri Lanka, currency LKR, fiscal year 1 April to 31 March.

After the wizard:

1. Set the payable account on the EPF, ETF and APIT salary components (Salary Component, Accounts table).
2. Create a Salary Structure from Basic Salary, Fixed Allowance and Transport Allowance;
   EPF, ETF and APIT are added to every slip automatically.
3. Assign the "Sri Lanka Standard" leave policy to each employee.
4. Load the 2026/27 public and Poya holidays into a Holiday List from the government calendar.
5. Set **ICT Asyst LK Invoice** and **ICT Asyst LK Quotation** as the default print
   formats (Customize Form), and add the company's Sampath account as the default
   company Bank Account so its details print on invoices.
6. Recurring invoices: on a submitted invoice, **Create > Auto Repeat**, monthly,
   with "Notify by email" ticked to send each new invoice to the customer.
7. Overdue reminders: on the Company, tick **Send overdue reminders** (Sri Lanka
   settings). Customers then get an email 1, 7, 14 and 30 days after the due date.
   Outgoing email must be set up first: Email Account for accounts@ictasyst.lk on
   smtp-relay.brevo.com:587 (TLS), with the Brevo SMTP key as password. The site
   needs `smtp_no_ehlo_after_auth = 1` (set by 30-create-site.sh) or Brevo rejects mail.
9. Staff from Microsoft 365: every enabled @codexlk.com account becomes an Employee
   (daily, read-only Graph sync in `ictasyst_lk/hr/entra_sync.py`), with a self-service
   login matched by Microsoft sign-in. Needs the Entra app (Office 365 Social Login Key,
   plus Graph `User.Read.All` application permission) and
   `bench --site <site> set-config lk_entra_tenant_id <tenant id>`. New records get a
   placeholder gender and birth date and are listed to HR Managers weekly; people
   disabled in Microsoft are flagged, never set to Left.
8. The company is not VAT- or SSCL-registered, so don't set the localisation app's
   VAT/SSCL templates as defaults on sales invoices.

Backups run inside the stack every 6 hours (`bench --site all backup`) and land in
the `sites` volume. Copy them off the VM (for example to the NAS) as well.

The site is served over plain HTTP on the LAN. For HTTPS, put it behind the data
centre's reverse proxy, or switch `compose_files` in `deploy/scripts/lib.sh` to
frappe_docker's `compose.https.yaml` once a public DNS name exists.
