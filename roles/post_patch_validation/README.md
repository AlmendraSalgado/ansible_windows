# post_patch_validation (Windows)

Pre-patch baseline and post-patch validation for Windows Server 2016-2025 over WinRM, with CVE verification and an HTML/JSON report.

| Playbook | When | What |
|---|---|---|
| `playbooks/pre_patch_snapshot.yml` | before patching | Readiness checks, CVE exposure, baseline saved to `C:\ProgramData\Ansible\PostPatchValidation\snapshot.json` |
| `playbooks/post_patch_validation.yml` | after patching + reboot | Same checks compared with the baseline, CVE remediation proof, host fails on any FAIL |

```bash
ansible-playbook playbooks/pre_patch_snapshot.yml  -u Administrator -k -e 'ppv_cves="CVE-2024-38063, CVE-2024-30078"' -e ppv_change_id=CHG0012345
# ... patch + reboot ...
ansible-playbook playbooks/post_patch_validation.yml -u Administrator -k -e 'ppv_cves="CVE-2024-38063, CVE-2024-30078"' -e ppv_change_id=CHG0012345
```

## CVE verification
1. The controller queries the Microsoft Security Update Guide API (`api.msrc.microsoft.com/sug/v2.0`) once per CVE for the title, severity, CVSS, exploitation status, and the KB and **fixed OS build** per product.
2. Each host is matched on its OS build (`CurrentBuild`) and compared on `UBR`. Because cumulative updates replace older KBs, the build comparison stays accurate when a newer CU has superseded the original fix KB.
3. As a fallback, or when MSRC data is unavailable, KB evidence comes from `Get-HotFix`, Windows Update history and `win_updates` search. You can map KBs manually: `"CVE-2024-38063:KB5041160"` or `ppv_cve_kbs`.

| Status | Meaning |
|---|---|
| REMEDIATED | OS build >= MSRC fixed build, or the fix KB is installed |
| PENDING_REBOOT | Fix KB installed, but the build won't update until a reboot |
| VULNERABLE | OS build is below the fixed build (shows whether Windows Update/WSUS offers the KB) |
| NOT_FOUND | Mapped KB is neither installed nor offered (possibly superseded) |
| NOT_AFFECTED | MSRC doesn't list this OS build |
| UNVERIFIED | No MSRC data and no KB mapping |

## Checks (`ppv_checks_enabled`)
- `reboot`: pending reboot keys, reboot since baseline, OS build change
- `patch_state`: outstanding updates, installs and failures since baseline, latest hotfix
- `services`: required services, automatic services stopped (trigger-start excluded), running before vs after
- `disk`: usage per fixed drive, C: free space for the cumulative update
- `resources`, `network` (gateway, DNS, domain secure channel, ports vs baseline, URL checks)
- `time`: W32Time source and last sync
- `security`: Defender real-time protection and signature age, firewall profiles (compared with baseline)
- `eventlog`: System/Application errors, bugchecks (event 1001), unexpected shutdowns (6008), WU failures (20)
- `apps`: IIS sites and app pools, SQL Server services (only when present)
- `custom`: your own PowerShell checks (`ppv_custom_checks`)

All host data is collected read-only in a single PowerShell round trip (`files/collect_state.ps1`). Thresholds and lists are in `defaults/main.yml`.

## Output
- `reports/windows_<phase>_patch_report_<timestamp>.html` and `.json` on the controller (`ppv_report_dir`)
- Console summary in the job output
- `set_stats`: `post_patch_status`, `post_patch_failures`, `post_patch_cves` (per host) for AAP workflow branching

> In AAP the execution environment's filesystem is temporary. Set `ppv_report_dir` to a persistent path, or add a step that uploads the report.
