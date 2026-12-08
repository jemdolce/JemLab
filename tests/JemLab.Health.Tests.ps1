# JemLab live infrastructure validation tests (Pester 5.5 or later). They query the running lab and change no
# configuration. The vault test signs in once with each inventoried account.
# Results describe the moment of the run. GPO existence does not prove application, backup timestamps do not prove a
# restore works, and a stored LAPS expiry does not test rotation or who can read the password.
# Needs PowerShell 7, Hyper-V rights on the host, the vault, all four VMs running, and the lab's backups, gMSA,
# shadow-copy task and LAPS setup.
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabPester.ps1            # everything
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabPester.ps1 -Tag AD    # one area
BeforeDiscovery {
    $Vms = 'DC01', 'DC02', 'FS01', 'WIN11-01'
    $Members = 'FS01', 'WIN11-01'
}
BeforeAll {
    Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
    Enter-LabLock | Out-Null      # overlapping PowerShell Direct sessions caused transient auth errors
    $script:Cred = Get-LabCredential 'JemLab-DomainAdmin'
    function On($vm, [scriptblock]$sb) { Invoke-Command -VMName $vm -Credential $script:Cred -ScriptBlock $sb }
    $script:Hv = @{}
    foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
        $x = Get-VM $v
        $script:Hv[$v] = [pscustomobject]@{ State = [string]$x.State; Hb = [string]$x.Heartbeat; Auto = $x.AutomaticCheckpointsEnabled; Type = [string]$x.CheckpointType; Nics = @(Get-VMNetworkAdapter -VMName $v | ForEach-Object SwitchName) }
    }
    $script:Ad = On 'DC01' {
        Import-Module ActiveDirectory, GroupPolicy
        [pscustomobject]@{
            Dcs = @(Get-ADDomainController -Filter * | ForEach-Object Name); Pdc = (Get-ADDomain).PDCEmulator; Schema = (Get-ADForest).SchemaMaster
            Repl = @(Get-ADReplicationPartnerMetadata -Target * -Scope Server | ForEach-Object { [pscustomobject]@{ Fail = $_.ConsecutiveReplicationFailures; Result = $_.LastReplicationResult } })
            Protected = @(Get-ADGroupMember 'Protected Users' | ForEach-Object SamAccountName); DomainAdmins = @(Get-ADGroupMember 'Domain Admins' | ForEach-Object SamAccountName)
            Locked = @(Search-ADAccount -LockedOut | ForEach-Object SamAccountName)
            PsoAdmin = (Get-ADUserResultantPasswordPolicy adm-jrivera).MinPasswordLength; PsoStd = (Get-ADUserResultantPasswordPolicy jrivera).MinPasswordLength
            Audit = @(auditpol /get /category:* | Select-String 'Success and Failure').Count
            Gpos = @('JemLab-DC-Audit', 'JemLab-Workstation-Baseline', 'JemLab-Server-Baseline', 'JemLab-User-Baseline', 'JemLab-Workstation-Hardening' | Where-Object { Get-GPO $_ -ErrorAction SilentlyContinue })
            Dcdiag = (dcdiag /q 2>&1 | Out-String)
        }
    }
    $script:Dc = @{}
    foreach ($d in 'DC01', 'DC02') {
        $script:Dc[$d] = On $d {
            [pscustomobject]@{ Stopped = @(Get-Service NTDS, ADWS, DNS, Netlogon, KDC, DFSR, W32Time | Where-Object Status -ne 'Running' | ForEach-Object Name)
                Shares = @(Get-SmbShare | Where-Object Name -in 'SYSVOL', 'NETLOGON').Count
                Srv = @(Resolve-DnsName _ldap._tcp.dc._msdcs.ad.jemlab.test -Type SRV | Where-Object Type -eq SRV).Count
                Adv = ((dcdiag /test:Advertising 2>&1 | Out-String) -match 'passed test Advertising'); Src = (w32tm /query /source) }
        }
    }
    $script:Mem = @{}
    foreach ($m in 'FS01', 'WIN11-01') {
        $script:Mem[$m] = On $m {
            $sc = Test-ComputerSecureChannel
            if (-not $sc) { Start-Sleep 15; $sc = Test-ComputerSecureChannel }
            [pscustomobject]@{ Domain = (Get-CimInstance Win32_ComputerSystem).Domain; Sc = [bool]$sc; Dns = ((Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object ServerAddresses).ServerAddresses -join ',') }
        }
    }
    $script:Fs = On 'FS01' {
        $s = Get-SmbShare | Where-Object Name -in 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Shared'
        [pscustomobject]@{ N = @($s).Count; Abe = @($s | Where-Object { $_.FolderEnumerationMode -eq 'AccessBased' -and $_.EncryptData }).Count
            Prot = @($s | ForEach-Object { (Get-Acl $_.Path).AreAccessRulesProtected } | Where-Object { $_ }).Count
            Admins = ((Get-LocalGroupMember Administrators).Name -join ','); Gmsa = (Test-ADServiceAccount gmsa-fs01) }
    }
    $script:Win = On 'WIN11-01' { [pscustomobject]@{ Sig = (Get-SmbClientConfiguration).RequireSecuritySignature } }
    $script:Def = @{}
    foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
        $script:Def[$v] = On $v { $m = Get-MpComputerStatus; [pscustomobject]@{ Platform = [version]$m.AMProductVersion; Age = $m.AntivirusSignatureAge; Rtp = $m.RealTimeProtectionEnabled } }
    }
    $script:Laps = On 'DC01' {
        Import-Module ActiveDirectory
        $ous = 'OU=Workstations,OU=Corp,OU=JemLab,DC=ad,DC=jemlab,DC=test', 'OU=Servers,OU=Corp,OU=JemLab,DC=ad,DC=jemlab,DC=test'
        [pscustomobject]@{
            Schema = [bool](Get-ADObject -SearchBase (Get-ADRootDSE).schemaNamingContext -Filter 'name -eq "ms-LAPS-EncryptedPassword"')
            Linked = @($ous | ForEach-Object { (Get-GPInheritance -Target $_).GpoLinks | Where-Object DisplayName -like 'JemLab-LAPS-*' }).Count
            Stored = @('WIN11-01', 'FS01' | Where-Object { (Get-ADComputer $_ -Properties 'msLAPS-PasswordExpirationTime').'msLAPS-PasswordExpirationTime' }).Count
        }
    }
    $script:Shadow = On 'FS01' { [pscustomobject]@{ Task = [bool](Get-ScheduledTask JemLab-ShadowCopy-C -ErrorAction SilentlyContinue); Snaps = @(Get-CimInstance Win32_ShadowCopy).Count } }
    $script:Lic = @{}
    foreach ($v in 'DC01', 'DC02', 'FS01', 'WIN11-01') {
        $script:Lic[$v] = On $v {
            $p = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | Where-Object Name -like 'Windows*' | Select-Object -First 1
            [pscustomobject]@{ Status = $p.LicenseStatus; Days = [math]::Round($p.GracePeriodRemaining / 1440) }
        }
    }
}

AfterAll { Exit-LabLock }

Describe 'Hyper-V' -Tag 'HyperV' {
    It '<_> is running with a heartbeat and only the lab NIC' -ForEach $Vms {
        $script:Hv[$_].State | Should -Be 'Running'; $script:Hv[$_].Hb | Should -BeLike 'Ok*'; $script:Hv[$_].Nics | Should -Be @('JemLab-Internal')
    }
    It '<_> has automatic checkpoints off and Production-only type' -ForEach $Vms { $script:Hv[$_].Auto | Should -BeFalse; $script:Hv[$_].Type | Should -Be 'ProductionOnly' }
}
Describe 'Active Directory' -Tag 'AD' {
    It 'has two domain controllers with the PDC and schema master on DC01' { $script:Ad.Dcs.Count | Should -Be 2; $script:Ad.Pdc | Should -BeLike 'DC01*'; $script:Ad.Schema | Should -BeLike 'DC01*' }
    It 'replicates with zero failures in every direction' { $script:Ad.Repl.Count | Should -BeGreaterOrEqual 2; ($script:Ad.Repl | Where-Object { $_.Fail -ne 0 -or $_.Result -ne 0 }).Count | Should -Be 0 }
    It '<_> runs its AD services, shares SYSVOL and NETLOGON, and publishes SRV records' -ForEach @('DC01', 'DC02') { $script:Dc[$_].Stopped.Count | Should -Be 0; $script:Dc[$_].Shares | Should -Be 2; $script:Dc[$_].Srv | Should -BeGreaterOrEqual 2 }
    It '<_> passes the dcdiag Advertising test' -ForEach @('DC01', 'DC02') { $script:Dc[$_].Adv | Should -BeTrue }
    It 'DC02 takes its time from DC01' { $script:Dc['DC02'].Src | Should -BeLike 'DC01*' }
    It 'dcdiag /q reports no failed core tests' { $script:Ad.Dcdiag | Should -Not -Match 'failed test (Connectivity|Replications|Services|Advertising|KnowsOfRoleHolders|MachineAccount|NCSecDesc|NetLogons|RidManager)' }
}
Describe 'Identity hardening' -Tag 'Identity' {
    It 'Protected Users holds exactly the three admin accounts and not Administrator' { ($script:Ad.Protected | Sort-Object) | Should -Be @('adm-jrivera', 'adm-mwebb', 'adm-pnair') }
    It 'password policies resolve (admin 15, standard 12)' { $script:Ad.PsoAdmin | Should -Be 15; $script:Ad.PsoStd | Should -Be 12 }
    It 'no account is locked out at the time of the run' { $script:Ad.Locked.Count | Should -Be 0 }
    It 'Domain Admins direct members are Administrator and RG-Tier0-Admins' { ($script:Ad.DomainAdmins | Sort-Object) | Should -Be @('Administrator', 'RG-Tier0-Admins') }
    It 'at least 11 audit subcategories are set to success and failure' { $script:Ad.Audit | Should -BeGreaterOrEqual 11 }
}
Describe 'Group Policy' -Tag 'GPO' {
    It 'the five JemLab baseline, hardening and audit GPOs exist' { $script:Ad.Gpos.Count | Should -Be 5 }
}
Describe 'Domain members' -Tag 'Clients' {
    It '<_> is joined, has a good secure channel and lists both DCs for DNS' -ForEach $Members { $script:Mem[$_].Domain | Should -Be 'ad.jemlab.test'; $script:Mem[$_].Sc | Should -BeTrue; $script:Mem[$_].Dns | Should -Be '192.168.77.10,192.168.77.11' }
    It 'WIN11-01 requires SMB signing' { $script:Win.Sig | Should -BeTrue }
}
Describe 'File server' -Tag 'FileServer' {
    It 'publishes six shares with access-based enumeration, encryption and protected ACLs' { $script:Fs.N | Should -Be 6; $script:Fs.Abe | Should -Be 6; $script:Fs.Prot | Should -Be 6 }
    It 'maps RG-ServerAdmins into local Administrators and FS01 can use the gMSA' { $script:Fs.Admins | Should -Match 'RG-ServerAdmins'; $script:Fs.Gmsa | Should -BeTrue }
}
Describe 'Licences' -Tag 'Licence' {
    It '<_> is licensed with more than 14 days left' -ForEach $Vms { $script:Lic[$_].Status | Should -Be 1; $script:Lic[$_].Days | Should -BeGreaterThan 14 }
}
Describe 'Defender' -Tag 'Defender' {
    It '<_> has a current antimalware platform, signatures at most 7 days old, and real-time protection on' -ForEach $Vms { $script:Def[$_].Platform | Should -BeGreaterOrEqual ([version]'4.18.2301.0'); $script:Def[$_].Age | Should -BeLessOrEqual 7; $script:Def[$_].Rtp | Should -BeTrue }
}
Describe 'Windows LAPS' -Tag 'LAPS' {
    It 'the schema is extended, both LAPS GPOs are linked, and WIN11-01 and FS01 have a stored password expiry' { $script:Laps.Schema | Should -BeTrue; $script:Laps.Linked | Should -Be 2; $script:Laps.Stored | Should -Be 2 }
}
Describe 'Backups and vault' -Tag 'Backup' {
    It 'both domain controllers have a system-state backup disk written within the last 14 days' { $f = @(Get-ChildItem C:\JemLab\backups -Filter '*-backup-target.vhdx' -File); $f.Count | Should -BeGreaterOrEqual 2; @($f | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) }).Count | Should -Be 0 }
    It 'FS01 has the scheduled shadow-copy task and at least one snapshot' { $script:Shadow.Task | Should -BeTrue; $script:Shadow.Snaps | Should -BeGreaterOrEqual 1 }
    It 'a DC01 export folder exists' { (Get-ChildItem C:\JemLab\backups -Directory -Filter 'DC01*').Count | Should -BeGreaterThan 0 }
    It 'no inventoried vault credential is missing, mismatched or rejected by AD' { $o = & pwsh -NoProfile -File C:\JemLab\scripts\Test-LabVault.ps1 2>&1 | Out-String; $o | Should -Not -Match 'AUTH-FAIL|MISMATCH|MISSING' }
}
