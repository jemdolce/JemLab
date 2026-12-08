# Health and configuration checks against the running lab, as a PASS/FAIL table. Makes no configuration changes,
# although it runs gpupdate and a temporary user-rights export on WIN11-01.
# A pass describes the moment of the run. Existence of a GPO, backup file or export does not prove that the policy
# applied or that a restore works.
# Needs PowerShell 7, Hyper-V rights on the host, the vault, all four VMs running, and the lab's backups, gMSA and
# shadow-copy task.
#   pwsh -NoProfile -File C:\JemLab\scripts\Test-LabHealth.ps1        Log: C:\JemLab\logs\labhealth-*.log
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
Enter-LabLock -TimeoutMinutes 20          # released when this process exits
$adm = Get-LabCredential 'JemLab-DomainAdmin'
$log = "C:\JemLab\logs\labhealth-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
$rows = [System.Collections.Generic.List[object]]::new()
function Check([string]$Area, [string]$Name, [scriptblock]$Test) {
    try { $r = & $Test; $ok = [bool]$r.Ok; $d = [string]$r.Detail } catch { $ok = $false; $d = $_.Exception.Message }
    $rows.Add([pscustomobject]@{ Area = $Area; Check = $Name; Result = $(if ($ok) { 'PASS' } else { 'FAIL' }); Detail = $d })
}
function On($vm, [scriptblock]$sb, $arg) { Invoke-Command -VMName $vm -Credential $adm -ScriptBlock $sb -ArgumentList $arg }

# Hyper-V
foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
    Check 'Hyper-V' "$v running, heartbeat OK, 1 lab NIC" { $x = Get-VM $v; $n = @(Get-VMNetworkAdapter -VMName $v); @{ Ok = ($x.State -eq 'Running' -and $x.Heartbeat -like 'Ok*' -and $n.Count -eq 1 -and $n[0].SwitchName -eq 'JemLab-Internal'); Detail = "$($x.State), $($x.Heartbeat), NICs: $(($n | % { $_.Name + '@' + $_.SwitchName }) -join ',')" } }
    Check 'Hyper-V' "$v automatic checkpoints off, Production type" { $x = Get-VM $v; @{ Ok = (-not $x.AutomaticCheckpointsEnabled -and $x.CheckpointType -eq 'ProductionOnly'); Detail = "auto=$($x.AutomaticCheckpointsEnabled) type=$($x.CheckpointType) checkpoints=$(@(Get-VMSnapshot -VMName $v).Count)" } }
}
# Active Directory
Check 'AD' 'Two DCs, all FSMO on DC01' { $r = On 'DC01' { [pscustomobject]@{ Dcs = @(Get-ADDomainController -Filter *).Count; Fsmo = ((Get-ADDomain).PDCEmulator + (Get-ADForest).SchemaMaster) } }; @{ Ok = ($r.Dcs -eq 2 -and $r.Fsmo -like 'DC01*DC01*'); Detail = "DCs=$($r.Dcs)" } }
Check 'AD' 'Replication: 0 failures both ways' { $r = On 'DC01' { repadmin /replsummary | Select-String '\d+\s*/\s*\d+' | % { $_.ToString().Trim() } }; @{ Ok = (@($r | Where-Object { $_ -notmatch '\b0\s*/\s*\d+\s+0' }).Count -eq 0 -and @($r).Count -ge 2); Detail = ($r -join ' | ') } }
foreach ($dc in 'DC01', 'DC02') {
    Check 'AD' "$dc services and shares" { $r = On $dc { [pscustomobject]@{ Stopped = @(Get-Service NTDS, ADWS, DNS, Netlogon, KDC, DFSR, W32Time | Where-Object Status -ne 'Running').Name -join ','; Shares = @(Get-SmbShare | Where-Object Name -in 'SYSVOL', 'NETLOGON').Count } }; @{ Ok = (-not $r.Stopped -and $r.Shares -eq 2); Detail = "stopped=[$($r.Stopped)] sysvol/netlogon shares=$($r.Shares)" } }
    Check 'AD' "$dc DNS SRV + advertising + time" { $r = On $dc { [pscustomobject]@{ Srv = @(Resolve-DnsName _ldap._tcp.dc._msdcs.ad.jemlab.test -Type SRV | Where-Object Type -eq SRV).Count; Adv = (dcdiag /test:Advertising 2>&1 | Out-String) -match 'passed test Advertising'; Src = (w32tm /query /source) } }; @{ Ok = ($r.Srv -ge 2 -and $r.Adv); Detail = "SRV=$($r.Srv) advertising=$($r.Adv) time source=$($r.Src)" } }
}
Check 'AD' 'dcdiag /q on DC01 (events older than 1 h ignored)' { $r = On 'DC01' { (dcdiag /q 2>&1 | Out-String).Trim() }; @{ Ok = ([string]::IsNullOrWhiteSpace($r) -or $r -notmatch 'failed test (Connectivity|Replications|Services|Advertising|KnowsOfRoleHolders|MachineAccount|NCSecDesc|NetLogons|RidManager)'); Detail = $(if ($r) { ($r -replace '\s+', ' ').Substring(0, [math]::Min(160, ($r -replace '\s+', ' ').Length)) } else { 'clean' }) } }
# Identity
Check 'Identity' 'Protected Users = the 3 adm accounts (not Administrator)' { $m = On 'DC01' { Get-ADGroupMember 'Protected Users' | % SamAccountName }; @{ Ok = (@($m).Count -eq 3 -and 'adm-jrivera' -in $m -and 'adm-pnair' -in $m -and 'adm-mwebb' -in $m -and 'Administrator' -notin $m); Detail = ($m -join ', ') } }
Check 'Identity' 'Fine-grained policies resolve (PSO-Admin 15, PSO-Standard 12)' { $r = On 'DC01' { [pscustomobject]@{ A = (Get-ADUserResultantPasswordPolicy adm-jrivera).MinPasswordLength; S = (Get-ADUserResultantPasswordPolicy jrivera).MinPasswordLength } }; @{ Ok = ($r.A -eq 15 -and $r.S -eq 12); Detail = "admin=$($r.A) standard=$($r.S)" } }
Check 'Identity' 'No account currently locked out' { $l = On 'DC01' { Search-ADAccount -LockedOut | % SamAccountName }; @{ Ok = (-not $l); Detail = $(if ($l) { $l -join ', ' } else { 'none' }) } }
Check 'Identity' 'Domain Admins direct members: only Administrator and RG-Tier0-Admins' { $m = On 'DC01' { Get-ADGroupMember 'Domain Admins' | % SamAccountName }; @{ Ok = (@($m | Where-Object { $_ -notin 'Administrator', 'RG-Tier0-Admins' }).Count -eq 0); Detail = ($m -join ', ') } }
Check 'Identity' 'Audit: at least 11 subcategories Success+Failure on DC01' { $c = On 'DC01' { @(auditpol /get /category:* | Select-String 'Success and Failure').Count }; @{ Ok = ($c -ge 11); Detail = "$c subcategories report Success and Failure" } }
# Group Policy and clients
Check 'GPO' 'Baseline, hardening and audit GPOs exist' { $g = On 'DC01' { Import-Module GroupPolicy; 'JemLab-DC-Audit', 'JemLab-Workstation-Baseline', 'JemLab-Server-Baseline', 'JemLab-User-Baseline', 'JemLab-Workstation-Hardening' | ForEach-Object { $x = Get-GPO $_ -ErrorAction SilentlyContinue; if ($x) { $_ } } }; @{ Ok = (@($g).Count -eq 5); Detail = "$(@($g).Count)/5 found" } }
foreach ($m in 'WIN11-01', 'FS01') { Check 'Clients' "$m domain member, secure channel, 2 DNS servers" { $r = On $m { [pscustomobject]@{ Dom = (Get-CimInstance Win32_ComputerSystem).Domain; Sc = [bool]((Test-ComputerSecureChannel) -or $(Start-Sleep 15; Test-ComputerSecureChannel)); Dns = ((Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object ServerAddresses).ServerAddresses -join ',') } }; @{ Ok = ($r.Dom -eq 'ad.jemlab.test' -and $r.Sc -and $r.Dns -eq '192.168.77.10,192.168.77.11'); Detail = "$($r.Dom) secure=$($r.Sc) DNS=$($r.Dns)" } } }
Check 'Clients' 'WIN11-01 SMB signing required, deny-logon right has 3+ entries' { $r = On 'WIN11-01' { gpupdate /force | Out-Null; [pscustomobject]@{ Sig = (Get-SmbClientConfiguration).RequireSecuritySignature; Deny = $(secedit /export /cfg "$env:TEMP\h.inf" /areas USER_RIGHTS | Out-Null; $line = (Get-Content "$env:TEMP\h.inf" | Select-String 'SeDenyInteractiveLogonRight' | Select-Object -First 1).ToString(); $line.Split(',').Count) } }; @{ Ok = ($r.Sig -and $r.Deny -ge 3); Detail = "signing=$($r.Sig) deny entries=$($r.Deny)" } }
# File server
Check 'FS01' '6 shares, access-based enum, encryption, inheritance off' { $r = On 'FS01' { $s = Get-SmbShare | Where-Object Name -in 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Shared'; [pscustomobject]@{ N = @($s).Count; Abe = @($s | Where-Object { $_.FolderEnumerationMode -eq 'AccessBased' -and $_.EncryptData }).Count; Inh = @($s | ForEach-Object { (Get-Acl $_.Path).AreAccessRulesProtected } | Where-Object { $_ }).Count } }; @{ Ok = ($r.N -eq 6 -and $r.Abe -eq 6 -and $r.Inh -eq 6); Detail = "shares=$($r.N) ABE+encrypted=$($r.Abe) inheritance off=$($r.Inh)" } }
Check 'FS01' 'RG-ServerAdmins local admin, gMSA works' { $r = On 'FS01' { [pscustomobject]@{ A = ((Get-LocalGroupMember Administrators).Name -join ','); G = (Test-ADServiceAccount gmsa-fs01) } }; @{ Ok = ($r.A -match 'RG-ServerAdmins' -and $r.G); Detail = "gMSA=$($r.G)" } }
# Licences
foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
    Check 'Licence' "$v licensed, days left" { $r = On $v { $p = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | Where-Object Name -like 'Windows*' | Select-Object -First 1; [pscustomobject]@{ S = $p.LicenseStatus; M = $p.GracePeriodRemaining } }; $days = [math]::Round($r.M / 1440); @{ Ok = ($r.S -eq 1 -and $days -gt 14); Detail = "status=$($r.S) days left=$days" } }
}
# Defender: an old antimalware platform cannot load new definitions, so check platform and definition age
foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
    Check 'Defender' "$v platform current, signatures <= 7 days, real-time on" { $r = On $v { $m = Get-MpComputerStatus; [pscustomobject]@{ P = $m.AMProductVersion; Age = $m.AntivirusSignatureAge; Rtp = $m.RealTimeProtectionEnabled } }; $pv = [version]$r.P; @{ Ok = ($pv -ge [version]'4.18.2301.0' -and $r.Age -le 7 -and $r.Rtp); Detail = "platform=$($r.P) signature age=$($r.Age) d realtime=$($r.Rtp)" } }
}
Check 'Backup' 'DC01 and DC02 system-state backup disks exist and are 14 days old or less' { $f = @(Get-ChildItem C:\JemLab\backups -Filter '*-backup-target.vhdx' -File); $old = @($f | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) }); @{ Ok = ($f.Count -ge 2 -and $old.Count -eq 0); Detail = (($f | ForEach-Object { "$($_.Name) $([math]::Round(((Get-Date) - $_.LastWriteTime).TotalDays,1)) d" }) -join '; ') } }
Check 'FS01' 'Scheduled shadow-copy task exists and a snapshot is present' { $r = On 'FS01' { [pscustomobject]@{ Task = [bool](Get-ScheduledTask JemLab-ShadowCopy-C -ErrorAction SilentlyContinue); Snaps = @(Get-CimInstance Win32_ShadowCopy).Count } }; @{ Ok = ($r.Task -and $r.Snaps -ge 1); Detail = "task=$($r.Task) snapshots=$($r.Snaps)" } }
Check 'Backup' 'DC01 export exists' { $p = Get-ChildItem C:\JemLab\backups -Directory -Filter 'DC01*' | Select-Object -First 1; @{ Ok = [bool]$p; Detail = "$($p.Name) $([math]::Round((Get-ChildItem $p.FullName -Recurse -File | Measure-Object Length -Sum).Sum / 1GB, 1)) GB (taken before DC02 existed: single-DC state, do not import next to a live DC)" } }
Check 'Backup' 'Vault inventory: no missing, mismatched or rejected credentials' { $o = & pwsh -NoProfile -File C:\JemLab\scripts\Test-LabVault.ps1 2>&1 | Out-String; @{ Ok = ($o -notmatch 'AUTH-FAIL|MISMATCH|MISSING'); Detail = 'Test-LabVault.ps1' } }

$rows | Format-Table Area, Check, Result, Detail -AutoSize -Wrap | Out-String -Width 250 | Tee-Object -FilePath $log
$fail = @($rows | Where-Object Result -eq 'FAIL').Count
"SUMMARY: $(@($rows).Count - $fail) of $(@($rows).Count) checks passed" | Tee-Object -FilePath $log -Append
if ($fail) { "FAILED: " + (($rows | Where-Object Result -eq 'FAIL' | ForEach-Object { $_.Check }) -join '; ') | Tee-Object -FilePath $log -Append }
