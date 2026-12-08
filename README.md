# JemLab

JemLab is a Windows enterprise infrastructure homelab built using Hyper-V. The environment consists of two domain controllers, a file server and a Windows 11 workstation operating on an isolated virtual network.

I built the lab to gain hands-on experience with Active Directory administration, Group Policy, identity and access management, Windows LAPS, infrastructure monitoring and PowerShell automation.

This repository contains the administrative scripts, infrastructure validation tests, helpdesk utilities and monitoring dashboard developed throughout the project.

## Lab environment

| Machine | Role | Address |
|---|---|---|
| `DC01` | Domain controller, DNS, PDC emulator | 192.168.77.10 |
| `DC02` | Second domain controller, DNS | 192.168.77.11 |
| `FS01` | File server | 192.168.77.20 |
| `WIN11-01` | Windows 11 workstation | 192.168.77.50 |

The domain is `ad.jemlab.test`. The lab network has no route to the internet; a virtual machine gets a temporary connection only for updates or activation. All people and accounts are fictional.

## Infrastructure and technologies

- Hyper-V and PowerShell Direct
- Active Directory Domain Services, DNS and Group Policy
- AGDLP security groups with NTFS and SMB permissions
- Separate admin accounts, Protected Users and fine-grained password policies
- Windows LAPS
- PowerShell 7, SecretManagement and SecretStore, Pester

Administrative separation, as built:

- **Admin OUs and role groups:** one admin account each for Tier 0, 1 and 2.
- **Delegation:** the helpdesk group can reset passwords and unlock accounts in the standard user OUs only.
- **Protected Users:** the three admin accounts. The built-in Administrator is left out on purpose.
- **Sign-in restrictions:** Tier 0 and Tier 1 admin groups are denied sign-in on workstations. There are no equivalent deny rules on servers or domain controllers. The `JemLab-Admin-Restrictions` GPO is an empty, unlinked placeholder.

## Repository structure

| Folder | Contents |
|---|---|
| `scripts` | Infrastructure deployment, security, maintenance and helpdesk scripts |
| `tests` | Pester validation tests |
| `commandcenter` | The read-only dashboard |
| `config` | Credential inventory template |
| `icons` | Icons for the two helpdesk tools |
| `images` | Screenshots |

| Area | Scripts |
|---|---|
| Deployment | `Set-DC01Network`, `Deploy-ADForest`, `Build-ADStructure`, `Join-Win11Client`, `Join-FS01`, `Build-FileServer`, `Promote-DC02` |
| Security | `Run-HardeningTest`, `Run-HardeningTiers`, `Test-ProtectedUsers`, `Deploy-LabLaps` |
| Updates and licenses | `Invoke-LabEgressWindow`, `Invoke-LabPatchCycle`, `Invoke-LabPatchWave`, `Activate-EvalVM`, `Check-Licenses` |
| Checks and reports | `Test-LabHealth`, `Invoke-LabPester`, `Test-DCFailover`, `Test-ShareAccess`, `Test-LabLogon`, `Test-LabVault`, `Get-LabActivityReport` |
| Helpdesk | `Show-LabAccountLookup`, `Test-LabNetwork` |
| Credentials | `JemLab.Vault`, `Initialize-LabVault`, `Enroll-LabCredential` |

The scripts support the deployment and administration of JemLab but do not constitute a complete automated installer. Some infrastructure and security configurations were completed manually. Validation scripts assume that these configurations are already in place.

The scripts expect to be in `C:\JemLab`, with `C:\JemLab\logs` present, and use the names and addresses above. Many of them change settings, so read a script before running it and use only a test environment.

## Helpdesk utilities

- **Account Lookup** shows a user's account details, lockout state on each domain controller and direct group memberships, and can unlock a locked account.
- **Network Check** tests name resolution, ping, and the SMB, Remote Desktop and WinRM ports.

For LAPS passwords the lab uses the open-source Simple LAPS GUI, which is credited below and not included here.

## Command Center

A read-only dashboard for virtual machines, Active Directory, replication, security events, patching, backups and configuration drift. Collectors run on the host and publish a static page to the workstation, so there is no web server. See [`commandcenter/README.md`](commandcenter/README.md).

## Infrastructure validation

`Test-LabHealth.ps1` and the Pester tests in `tests` are live infrastructure validation tests: they query the running lab. A pass reflects the lab at the time of the run. Group Policy application, backup restores and LAPS access control were tested separately.

They need PowerShell 7, Hyper-V rights on the host, the vault, all four virtual machines running and Pester 5.5 or later.

The dashboard has its own offline smoke test using synthetic data:

```powershell
node commandcenter/tests/render-smoke.test.js
```

## Credential management

No passwords are stored in this repository. Scripts prompt for them or read them from a SecretStore vault on the host.

- Run `Initialize-LabVault.ps1` once, then `Enroll-LabCredential.ps1`. Enrollment creates `config/account-inventory.csv`, which lists account and secret names but no passwords. It is excluded from Git; `config/account-inventory.example.csv` shows the columns.
- The vault has no password so that scripts can run unattended. Processes running under the same Windows account can access the vault.
- Much of the automation, including the dashboard collectors, uses the domain Administrator credential. This is a limitation of the lab's credential architecture.
- `Test-DCFailover.ps1` and `Test-ShareAccess.ps1` pass test passwords to `net use` on the command line, where process auditing could record them.

## Lab screenshots

**The Command Center dashboard**, opened on the Windows 11 workstation.

![Command Center dashboard showing machine, replication, sign-in and backup status](images/command-center.png)

**Account Lookup**, about to unlock a simulated user account.

![Account Lookup window showing a locked account and a confirmation to unlock it](images/account-lookup.png)

**Pester tests**, output from one run during the project (40 of 40 passing).

![Pester test output ending with 40 of 40 tests passed](images/pester-tests.png)

## References and acknowledgments

Account Lookup adapts some approaches from [ADTools](https://github.com/RobHolme/ADTools) by Rob Holme (MIT), with its notice in [`scripts/THIRD-PARTY-NOTICES.txt`](scripts/THIRD-PARTY-NOTICES.txt). Tommy Maynard's user lookup form was a reference for its window layout, Jeff Hicks' Hyper-V health report was a reference for the dashboard, and the LAPS window is [Simple LAPS GUI](https://github.com/htcfreek/SimpleLapsGui) by htcfreek (MIT). The full list is in [`REFERENCES.md`](REFERENCES.md).
