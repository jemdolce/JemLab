# References and acknowledgments

Documentation, projects and articles for the technologies and approaches in this repository, grouped by subject. Microsoft pages are from Microsoft Learn.

## Hyper-V

- [Create a virtual switch for Hyper-V virtual machines](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/create-a-virtual-switch-for-hyper-v-virtual-machines) (Microsoft): switch types, including the internal switch that isolates the lab.
- [Working with Hyper-V and Windows PowerShell](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/powershell) (Microsoft): reference for Hyper-V virtual machine management.
- [Hyper-V PowerShell module](https://learn.microsoft.com/en-us/powershell/module/hyper-v/) (Microsoft): cmdlets for virtual machines, adapters, disks and checkpoints.
- [Choose between standard or production checkpoints](https://learn.microsoft.com/en-us/virtualization/hyper-v-on-windows/user-guide/checkpoints) (Microsoft): the checkpoint type the health check expects.
- [Manage Hyper-V Integration Services](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/manage-hyper-v-integration-services) (Microsoft): includes the time synchronization service.

## PowerShell Direct

- [Manage Windows virtual machines with PowerShell Direct](https://learn.microsoft.com/en-us/virtualization/hyper-v-on-windows/user-guide/powershell-direct) (Microsoft): how the scripts run commands and copy files into the virtual machines without a network connection.

## Active Directory Domain Services

- [Active Directory Domain Services overview](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/virtual-dc/active-directory-domain-services-overview) (Microsoft): the role the two domain controllers run.
- [Install-ADDSForest](https://learn.microsoft.com/en-us/powershell/module/addsdeployment/install-addsforest) and [Install-ADDSDomainController](https://learn.microsoft.com/en-us/powershell/module/addsdeployment/install-addsdomaincontroller) (Microsoft): forest creation and the second domain controller.
- [Active Directory replication concepts](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/replication/active-directory-replication-concepts) (Microsoft): what replicates between domain controllers.
- [FSMO roles](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/fsmo-roles) (Microsoft): the PDC emulator, including its part in password and lockout processing.
- [How the Windows Time service works](https://learn.microsoft.com/en-us/windows-server/networking/windows-time-service/how-the-windows-time-service-works) (Microsoft): the domain time hierarchy.
- [Virtualized domain controller architecture](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/virtual-dc/virtualized-domain-controller-architecture) (Microsoft) and [Detect and recover from a USN rollback](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/detect-and-recover-from-usn-rollback) (Microsoft): why the scripts take no checkpoints of domain controllers before patching.
- [Active Directory Recycle Bin](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/adac/active-directory-recycle-bin) (Microsoft): enabled by the structure script.
- [RFC 2606, Reserved Top Level DNS Names](https://www.rfc-editor.org/rfc/rfc2606) (IETF): why the domain ends in `.test`.

## Administrative tiering

- [Enterprise access model](https://learn.microsoft.com/en-us/security/privileged-access-workstations/privileged-access-access-model) (Microsoft): the tier concept behind the separate admin accounts and workstation sign-in restrictions.
- [Protected Users security group](https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group) (Microsoft): what membership blocks.
- [Best practices for securing Active Directory](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/best-practices-for-securing-active-directory) (Microsoft): privileged account guidance.

## Organizational units and Group Policy

- [Group Policy overview](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2012-r2-and-2012/hh831791(v=ws.11)) (Microsoft, archived): how policy objects are linked and applied.
- [Windows security baselines](https://learn.microsoft.com/en-us/windows/security/operating-system-security/device-management/windows-security-configuration-framework/windows-security-baselines) (Microsoft): background for the baseline policies.
- [gpresult](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/gpresult) (Microsoft): checking which policies applied.
- [Fine-grained password policies](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/adac/fine-grained-password-policies) (Microsoft): the two password policy objects.

## AGDLP and security groups

- [Active Directory security groups](https://learn.microsoft.com/en-us/windows/security/identity-protection/access-control/active-directory-security-groups) (Microsoft): group scopes and nesting.

## NTFS and SMB permissions

- [SMB security enhancements](https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-security) (Microsoft): SMB signing and encryption.
- [Set-SmbShare](https://learn.microsoft.com/en-us/powershell/module/smbshare/set-smbshare) (Microsoft): access-based enumeration and share encryption.
- [Volume Shadow Copy Service](https://learn.microsoft.com/en-us/windows-server/storage/file-server/volume-shadow-copy-service) (Microsoft): the snapshots behind Previous Versions on the file server.
- [icacls](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/icacls) (Microsoft): folder permissions for the Command Center.

## Windows LAPS

- [Windows LAPS overview](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-overview) (Microsoft): local administrator password management.
- [Windows LAPS with Active Directory](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-scenarios-windows-server-active-directory) (Microsoft): schema, permissions and policy steps.
- [Windows LAPS policy settings](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-management-policy-settings) (Microsoft): the settings written to the LAPS policies, including the authorized decryptor.
- [Get-LapsADPassword](https://learn.microsoft.com/en-us/powershell/module/laps/get-lapsadpassword) (Microsoft): password retrieval.

## PowerShell SecretManagement and SecretStore

- [SecretManagement and SecretStore overview](https://learn.microsoft.com/en-us/powershell/utility-modules/secretmanagement/overview) (Microsoft): the modules behind the lab vault.
- [Security concepts](https://learn.microsoft.com/en-us/powershell/utility-modules/secretmanagement/security-concepts) (Microsoft): how secrets are protected, including without a vault password.
- [Set-SecretStoreConfiguration](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.secretstore/set-secretstoreconfiguration) (Microsoft): the authentication and interaction settings.
- [PrincipalContext.ValidateCredentials](https://learn.microsoft.com/en-us/dotnet/api/system.directoryservices.accountmanagement.principalcontext.validatecredentials) (Microsoft): credential validation before enrollment.
- [RandomNumberGenerator.GetInt32](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.randomnumbergenerator.getint32) (Microsoft): random password generation.

## Windows event logging

- [Advanced security auditing](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/advanced-security-auditing) (Microsoft): the audit subcategories set on the domain controllers.
- Event reference pages (Microsoft): [4624](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4624) successful logon, [4625](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4625) failed logon, [4724](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4724) password reset, [4740](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4740) lockout, [4767](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4767) unlock, [4771](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4771) Kerberos pre-authentication failure.

## Windows Update administration and licensing

- [Windows Update Agent API](https://learn.microsoft.com/en-us/windows/win32/wua_sdk/portal-client) (Microsoft): the programming interface the patch cycle script uses to search for, download and install updates.
- [slmgr.vbs options](https://learn.microsoft.com/en-us/windows-server/get-started/activation-slmgr-vbs-options) (Microsoft): license status and activation commands.
- [Microsoft Evaluation Center](https://www.microsoft.com/en-us/evalcenter) (Microsoft): the evaluation editions the lab runs.

## Pester

- [Pester quick start](https://pester.dev/docs/quick-start) (Pester project): the framework used for the validation tests.

## Helpdesk utilities

Acknowledgments:

- [ADTools](https://github.com/RobHolme/ADTools) by Rob Holme (MIT License). Account Lookup adapts its approach to checking lockout state on each domain controller, its account search filter, reading `IsAccountLocked` and its list of account option names. The license text is in [`scripts/THIRD-PARTY-NOTICES.txt`](scripts/THIRD-PARTY-NOTICES.txt).
- [Active Directory User Lookup Form](https://gist.github.com/tommymaynard/b833e7fa33dd76f2484b73db58a7d281) by Tommy Maynard. Reference for the Account Lookup window layout.
- [Simple LAPS GUI](https://github.com/htcfreek/SimpleLapsGui) by htcfreek (MIT License). Release 2.5.0 is the LAPS lookup window used on the lab workstation, with the window title and icon changed.

Documentation:

- [DirectorySearcher](https://learn.microsoft.com/en-us/dotnet/api/system.directoryservices.directorysearcher) and [DirectoryEntry](https://learn.microsoft.com/en-us/dotnet/api/system.directoryservices.directoryentry) (Microsoft): directory queries without the Active Directory module.
- [IADsUser](https://learn.microsoft.com/en-us/windows/win32/api/iads/nn-iads-iadsuser) (Microsoft): the `IsAccountLocked` property.
- Attribute pages (Microsoft): [lockoutTime](https://learn.microsoft.com/en-us/windows/win32/adschema/a-lockouttime), [badPwdCount](https://learn.microsoft.com/en-us/windows/win32/adschema/a-badpwdcount), [lastLogonTimestamp](https://learn.microsoft.com/en-us/windows/win32/adschema/a-lastlogontimestamp), [msDS-UserPasswordExpiryTimeComputed](https://learn.microsoft.com/en-us/windows/win32/adschema/a-msds-userpasswordexpirytimecomputed).
- [RFC 4515, LDAP search filter strings](https://datatracker.ietf.org/doc/html/rfc4515) (IETF): escaping typed text.
- [Windows Forms](https://learn.microsoft.com/en-us/dotnet/desktop/winforms/) (Microsoft): the tool windows.
- [Resolve-DnsName](https://learn.microsoft.com/en-us/powershell/module/dnsclient/resolve-dnsname), [Test-Connection](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/test-connection) and [TcpClient](https://learn.microsoft.com/en-us/dotnet/api/system.net.sockets.tcpclient) (Microsoft): the network checks.
- [Service overview and network port requirements](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements) (Microsoft): the ports Network Check tests.

## Infrastructure monitoring and the Command Center

- [My PowerShell Hyper-V Health Report](https://jdhitsolutions.com/blog/powershell/7047/my-powershell-hyper-v-health-report/) by Jeff Hicks. Reference for collecting Hyper-V host and virtual machine health data and presenting the results in a self-contained report.
- [Measure-VM](https://learn.microsoft.com/en-us/powershell/module/hyper-v/measure-vm) (Microsoft): resource metering fields.

### Additional infrastructure monitoring and reporting resources

- [Hyper-V-Report](https://github.com/tsmagnum/Hyper-V-Report) (tsmagnum, GPL-3.0): Hyper-V reporting.
- [Testimo](https://github.com/EvotecIT/Testimo) (Evotec): Active Directory health checks.
- [EventViewerX](https://github.com/EvotecIT/EventViewerX) (Evotec): event log queries.
- [windows_exporter](https://github.com/prometheus-community/windows_exporter) (Prometheus community): Windows metrics collection.
- [PSWriteHTML](https://github.com/EvotecIT/PSWriteHTML) (Evotec): HTML report generation from PowerShell.
- [Pode](https://github.com/Badgerati/Pode) (Badgerati) and its [documentation](https://badgerati.github.io/Pode/latest/): a PowerShell web server, considered as a way to host the dashboard.
- [How to Create a PowerShell Powered Web Server Using Pode](https://petri.com/how-to-create-a-powershell-powered-web-server-using-pode/) by Adam Bertram (Petri): introduction to serving pages and data with Pode.
- [PowerShell Universal Dashboard from start to finish](https://www.youtube.com/watch?v=6nPGEIFqlXw) by Adam Driscoll (PowerShell.org, video): a PowerShell dashboard framework, an alternative to the static page used here.
