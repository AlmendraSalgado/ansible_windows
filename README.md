# ansible_windows

Demo and utility playbooks for managing Windows servers with Ansible / AAP.

## Prerequisites

1. Install collections:

```bash
ansible-galaxy collection install -r collections/requirements.yml
```

2. On each Windows host, enable WinRM (already used by the AWS Windows bootstrap):

- Script: [`ConfigureRemotingForAnsible.ps1`](ConfigureRemotingForAnsible.ps1)
- Opens WinRM HTTP `5985` and HTTPS `5986`

3. Edit inventory:

- [`inventory/hosts.yml`](inventory/hosts.yml) — hostnames / IPs
- [`inventory/group_vars/windows.yml`](inventory/group_vars/windows.yml) — WinRM connection settings
- Provide `ansible_user` / `ansible_password` via CLI, vault, or AAP credentials

## Quick start (connectivity)

```bash
cd ansible_windows
ansible-playbook playbooks/get_info.yml -u Administrator -k
```

`get_info.yml` pings every host over WinRM and prints key facts (hostname, OS, IPs). Limit to one host with `-l <host>`.

## Demo playbooks

| Playbook | Purpose |
|---|---|
| `playbooks/manage_services.yml` | Start / stop / restart a Windows service |
| `playbooks/manage_local_admins.yml` | Query / add / remove local Administrators |
| `playbooks/standard_server_build.yml` | Starter template for a standard server build |
| `playbooks/get_info.yml` | Validate inventory + WinRM, show key host facts |
| `playbooks/pre_patch_snapshot.yml` | Pre-patch readiness + baseline + CVE exposure report |
| `playbooks/post_patch_validation.yml` | Post-patch validation vs baseline + CVE remediation report (see [role README](roles/post_patch_validation/README.md)) |
| `playbooks/setup_adcs_ca.yml` | Install/configure Windows AD CS (CA) |
| `playbooks/request_cert_adcs.yml` | Request or renew cert from that CA |
| `playbooks/install_iis.yaml` | Existing IIS demo (feature + service + sites) |
| `playbooks/chocolatey_install_packages.yaml` | Existing Chocolatey package install |
| `playbooks/check_windows_updates.yaml` | Existing Windows Update search |

### Windows AD CS (internal CA)

Different from ACME (Sectigo/DigiCert/Step). Lab path: Standalone Root CA (no AD required), then request/renew with `certreq`.

**1. Setup CA** (inventory group `adcs_ca`, or same host as `win01` for a single-box lab):

```bash
ansible-playbook playbooks/setup_adcs_ca.yml -e @vars/ca_adcs_setup.yml
```

Copy `adcs_config` from the play summary (or `certs/ca/meta.json`) into `vars/ca_adcs.yml`.

**2. Request / renew certificate:**

```bash
ansible-playbook playbooks/request_cert_adcs.yml \
  -e @vars/ca_adcs.yml -e @vars/cert_adcs_example.yml
```

| Extra var | Meaning |
|---|---|
| `cert_action=auto` | Enroll if missing or within `remaining_days` (default) |
| `cert_action=request` | Always enroll |
| `cert_action=renew` | Enroll only when near expiry |
| `force_renew=true` | Force re-issue |

Artifacts land under `certs/<cert_cn>/` (`cert.pfx`, `cert.cer`, optional PEM files).

For domain environments set `adcs_ca_type: EnterpriseRootCA` in setup vars and optionally `adcs_enroll_method: get_certificate` + `adcs_template: WebServer` in `vars/ca_adcs.yml`.

### Manage services

```bash
ansible-playbook playbooks/manage_services.yml \
  -e "service_name=Spooler service_state=stopped"

ansible-playbook playbooks/manage_services.yml \
  -e "service_name=Spooler service_state=started"

ansible-playbook playbooks/manage_services.yml \
  -e "service_name=Spooler service_state=restarted"
```

Optional: `-e "service_start_mode=auto"`

### Local admin management

```bash
ansible-playbook playbooks/manage_local_admins.yml -e "admin_action=query"

ansible-playbook playbooks/manage_local_admins.yml \
  -e '{"admin_action":"add","admin_users":["demoadmin"],"create_local_user":true,"local_user_password":"ChangeMe123!"}'

ansible-playbook playbooks/manage_local_admins.yml \
  -e '{"admin_action":"remove","admin_users":["demoadmin"]}'
```

### Standard server build template

Edit [`vars/standard_server_build.yml`](vars/standard_server_build.yml), then:

```bash
ansible-playbook playbooks/standard_server_build.yml
```

Sections are skipped when their lists are empty (features, packages, services, admins, firewall). You can later extend this with IIS (`install_iis.yaml`) or SQL (`install_ms_sql.yaml` / `roles/ms_sql_server`).

## Inventory notes

Default connection (HTTPS / NTLM) is in `inventory/group_vars/windows.yml`.

For lab HTTP WinRM, switch to:

```yaml
ansible_port: 5985
ansible_winrm_scheme: http
ansible_winrm_transport: basic
```

`ansible.cfg` points at `inventory/hosts.yml` so you can run playbooks from the repo root without `-i`.

## Useful links

- https://learn.microsoft.com/en-us/sql/database-engine/install-windows/install-sql-server-from-the-command-prompt?view=sql-server-ver16
- https://learn.microsoft.com/en-us/sql/database-engine/install-windows/install-sql-server-using-a-configuration-file?view=sql-server-ver16
- https://docs.ansible.com/ansible/latest/os_guide/windows_winrm.html
