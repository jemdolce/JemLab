# Windows LAPS for the Workstations OU (local account labadmin) and Servers OU (built-in Administrator), in stages.
# Domain controllers are not included. Run after the DCs and target machines have the April 2023 update or later.
#   -Stage Preflight   read-only checks
#   -Stage Apply       schema extension (permanent), OU permissions, GPOs; asks you to type LAPS
#   -Stage Test        rotation, retrieval and permission tests. Rotates both local passwords. The password is read into
#                      memory to try a logon; it is not printed or logged. Needs the jrivera vault credential.
#   -Stage Undo        unlinks the GPOs and restores the OU permissions saved before Apply, which also reverts any
#                      later changes to those OU permissions. The schema stays.
# This script does not set an authorized password decryptor, so by default only Domain Admins can decrypt. In my lab
# I added decryptor groups for the helpdesk and server admins afterwards, by hand in Group Policy.
#   pwsh -NoProfile -File C:\JemLab\scripts\Deploy-LabLaps.ps1 -Stage Preflight
# Needs the vault credential and C:\JemLab\logs. Log: C:\JemLab\logs\laps-<stage>-*.log
param([Parameter(Mandatory)][ValidateSet('Preflight', 'Apply', 'Test', 'Undo')][string]$Stage)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -Stage $Stage; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$log = "C:\JemLab\logs\laps-$($Stage.ToLower())-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$cred = Get-LabCredential 'JemLab-DomainAdmin'
$Dn = 'DC=ad,DC=jemlab,DC=test'
$Targets = @(
    @{ Name = 'Workstations'; Ou = "OU=Workstations,OU=Corp,OU=JemLab,$Dn"; Gpo = 'JemLab-LAPS-Workstations'; Account = 'labadmin'; Reader = 'RG-Helpdesk'; Vm = 'WIN11-01' },
    @{ Name = 'Servers'; Ou = "OU=Servers,OU=Corp,OU=JemLab,$Dn"; Gpo = 'JemLab-LAPS-Servers'; Account = ''; Reader = 'RG-ServerAdmins'; Vm = 'FS01' })
$BackupDir = 'C:\JemLab\backups\laps-pre'
function OnDc([scriptblock]$sb, $arg) { Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock $sb -ArgumentList $arg }

Log "LAPS stage '$Stage' at $(Get-Date -Format s)"
switch ($Stage) {
    'Preflight' {
        $r = OnDc {
            $cmd = [bool](Get-Command Update-LapsADSchema -ErrorAction SilentlyContinue)
            $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
            $sch = [bool](Get-ADObject -SearchBase (Get-ADRootDSE).schemaNamingContext -Filter 'name -eq "ms-LAPS-EncryptedPassword"' -ErrorAction SilentlyContinue)
            [pscustomobject]@{ Cmdlets = $cmd; Ubr = $ub; SchemaExtended = $sch; SchemaAdmins = ((Get-ADGroupMember 'Schema Admins' | ForEach-Object SamAccountName) -join ','); SchemaMaster = (Get-ADForest).SchemaMaster; DomainMode = [string](Get-ADDomain).DomainMode }
        }
        Log "DC01: LAPS cmdlets present=$($r.Cmdlets); build UBR=$($r.Ubr); schema already extended=$($r.SchemaExtended); Schema Admins=[$($r.SchemaAdmins)]; schema master=$($r.SchemaMaster); domain mode=$($r.DomainMode)"
        foreach ($t in $Targets) {
            $g = Invoke-Command -VMName $t.Vm -Credential $cred -ScriptBlock {
                $acct = @(Get-LocalUser | ForEach-Object { "$($_.Name)=$(if ($_.Enabled) { 'enabled' } else { 'disabled' })" }) -join ', '
                [pscustomobject]@{ Cmdlets = [bool](Get-Command Invoke-LapsPolicyProcessing -ErrorAction SilentlyContinue); Ubr = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR; Accounts = $acct } }
            Log "$($t.Vm): LAPS cmdlets present=$($g.Cmdlets); build UBR=$($g.Ubr); local accounts: $($g.Accounts)"
        }
        $ok = $r.Cmdlets -and $r.SchemaMaster -like 'DC01*' -and $r.SchemaAdmins -match 'Administrator'
        Log $(if ($ok) { 'PREFLIGHT: ready for Apply (type LAPS when asked).' } else { 'PREFLIGHT: NOT ready. Patch the DCs first (Windows LAPS needs the April 2023 or later update).' })
    }
    'Apply' {
        $pf = OnDc { [bool](Get-Command Update-LapsADSchema -ErrorAction SilentlyContinue) }
        if (-not $pf) { throw 'Windows LAPS cmdlets are missing on DC01: patch first.' }
        $h = & pwsh -NoProfile -File C:\JemLab\scripts\Test-LabHealth.ps1 2>&1 | Out-String
        if ($h -notmatch 'SUMMARY: (\d+) of (\d+)' -or $Matches[1] -ne $Matches[2]) { throw 'Lab health is not 100% green; not changing anything.' }
        Log 'Health gate passed.'
        if ((Read-Host 'Type LAPS to extend the schema (permanent) and apply the LAPS policy') -cne 'LAPS') { Log 'Cancelled. Nothing changed.'; return }
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        # saved for rollback: OU security descriptors and GPO backups
        $sd = OnDc { param($ous) Import-Module ActiveDirectory; $ous | ForEach-Object { [pscustomobject]@{ Ou = $_; Sddl = ((Get-Acl "AD:\$_").Sddl) } } } ($Targets | ForEach-Object { $_.Ou })
        if (Test-Path "$BackupDir\ou-sddl.json") { Log "Keeping the existing pre-change OU security descriptors in $BackupDir\ou-sddl.json (a previous Apply was interrupted; the original backup must not be overwritten)." }
        else { $sd | ConvertTo-Json | Set-Content "$BackupDir\ou-sddl.json" -Encoding UTF8; Log "Saved OU security descriptors to $BackupDir\ou-sddl.json (used by -Stage Undo)." }
        OnDc { Import-Module GroupPolicy; New-Item -ItemType Directory -Path C:\Windows\Temp\gpo-pre -Force | Out-Null; Backup-GPO -All -Path C:\Windows\Temp\gpo-pre | Out-Null } | Out-Null
        Log 'All GPOs backed up on DC01 (C:\Windows\Temp\gpo-pre).'

        Log "`n-- 1. Schema extension (on the schema master DC01)"
        OnDc { Import-Module LAPS; Update-LapsADSchema -Confirm:$false } | Out-Null
        Log 'Update-LapsADSchema completed.'
        Start-Sleep -Seconds 20

        Log "`n-- 2. Permissions and 3. policy per OU"
        foreach ($t in $Targets) {
            $res = OnDc {
                param($t)
                Import-Module LAPS, GroupPolicy
                Set-LapsADComputerSelfPermission -Identity $t.Ou | Out-Null
                Set-LapsADReadPasswordPermission -Identity $t.Ou -AllowedPrincipals "JEMLABAD\$($t.Reader)" | Out-Null
                Set-LapsADResetPasswordPermission -Identity $t.Ou -AllowedPrincipals "JEMLABAD\$($t.Reader)" | Out-Null
                $gpo = Get-GPO -Name $t.Gpo -ErrorAction SilentlyContinue
                if (-not $gpo) { $gpo = New-GPO -Name $t.Gpo -Comment 'Windows LAPS policy (JemLab)' }
                $k = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\LAPS'      # the key the LAPS.admx template writes
                Remove-GPRegistryValue -Name $t.Gpo -Key 'HKLM\SOFTWARE\Policies\Microsoft\Windows\LAPS' -ErrorAction SilentlyContinue | Out-Null   # remove values an earlier version wrote to the wrong key
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName BackupDirectory -Type DWord -Value 2 | Out-Null          # 2 = Active Directory
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName ADPasswordEncryptionEnabled -Type DWord -Value 1 | Out-Null
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName PasswordComplexity -Type DWord -Value 4 | Out-Null        # large + small + digits + specials
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName PasswordLength -Type DWord -Value 20 | Out-Null
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName PasswordAgeDays -Type DWord -Value 30 | Out-Null
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName PostAuthenticationResetDelay -Type DWord -Value 24 | Out-Null
                Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName PostAuthenticationActions -Type DWord -Value 3 | Out-Null  # reset password and log the account off
                if ($t.Account) { Set-GPRegistryValue -Name $t.Gpo -Key $k -ValueName AdministratorAccountName -Type String -Value $t.Account | Out-Null }
                $linked = @((Get-GPInheritance -Target $t.Ou).GpoLinks | Where-Object DisplayName -eq $t.Gpo).Count
                if (-not $linked) { New-GPLink -Name $t.Gpo -Target $t.Ou -LinkEnabled Yes | Out-Null }
                "GPO $($t.Gpo) linked to $($t.Ou)"
            } $t
            Log $res
            $acl = OnDc { param($ou) (dsacls $ou | Select-String 'LAPS|msLAPS' | ForEach-Object { $_.ToString().Trim() }) -join ' | ' } $t.Ou
            Log "  ACL entries mentioning LAPS on $($t.Name): $(if ($acl) { $acl.Substring(0, [math]::Min(300, $acl.Length)) } else { '(none found: verify)' })"
        }
        Log "`nApply finished. Run -Stage Test next (machines process policy on their next refresh; the test forces it)."
    }
    'Test' {
        $pass = 0; $fail = 0
        function T([string]$n, [bool]$ok, [string]$d) { if ($ok) { $script:pass++ } else { $script:fail++ }; Log ("{0,-6} {1}  {2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $n, $d) }
        foreach ($t in $Targets) {
            Log "`n== $($t.Vm) ($($t.Name))"
            $before = Invoke-Command -VMName $t.Vm -Credential $cred -ArgumentList $t.Account -ScriptBlock {
                param($acct) gpupdate /force | Out-Null; Start-Sleep 5; Import-Module LAPS; Invoke-LapsPolicyProcessing; Start-Sleep 15
                $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-LAPS/Operational'; StartTime = (Get-Date).AddMinutes(-10) } -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id)" })
                [pscustomobject]@{ Events = ($ev | Select-Object -Unique) -join ','; Policy = [bool](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\State' -ErrorAction SilentlyContinue) } }
            T "$($t.Vm): LAPS processed policy (event 10018 = password stored in AD)" ($before.Events -match '10018') "events seen: $($before.Events)"
            $pw1 = OnDc { param($n) Import-Module LAPS; $x = Get-LapsADPassword -Identity $n -AsPlainText -ErrorAction Stop; [pscustomobject]@{ Account = $x.Account; Hash = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($x.Password)))); Expires = $x.ExpirationTimestamp; Len = $x.Password.Length; Pw = $x.Password } } $t.Vm
            T "$($t.Vm): password retrievable from AD by a Domain Admin" ($pw1.Len -eq 20) "account=$($pw1.Account), length=$($pw1.Len), expires=$($pw1.Expires)"
            $local = ($pw1.Account -replace '^.*\\', '')
            $logon = Invoke-Command -VMName $t.Vm -Credential $cred -ArgumentList $local, $pw1.Pw -ScriptBlock {
                param($u, $p)
                if (-not ('LabLaps.N' -as [type])) { Add-Type -Namespace LabLaps -Name N -MemberDefinition '[DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] public static extern bool LogonUser(string u, string d, string p, int t, int pr, out System.IntPtr tok); [DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);' }
                $h = [IntPtr]::Zero; $ok = [LabLaps.N]::LogonUser($u, $env:COMPUTERNAME, $p, 3, 0, [ref]$h); $e = [Runtime.InteropServices.Marshal]::GetLastWin32Error(); if ($ok) { [void][LabLaps.N]::CloseHandle($h) }; "$ok|$e" }
            T "$($t.Vm): the retrieved password really is the local account's password (network logon)" ($logon -like 'True*') "LogonUser result: $logon"
            # rotation
            $null = Invoke-Command -VMName $t.Vm -Credential $cred -ScriptBlock { Import-Module LAPS; Reset-LapsPassword; Start-Sleep 20 }
            $pw2 = OnDc { param($n) Import-Module LAPS; $x = Get-LapsADPassword -Identity $n -AsPlainText; [pscustomobject]@{ Hash = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($x.Password)))); Expires = $x.ExpirationTimestamp } } $t.Vm
            T "$($t.Vm): forced rotation produced a NEW password in AD" ($pw2.Hash -ne $pw1.Hash) "hashes differ: $($pw2.Hash -ne $pw1.Hash); next expiry $($pw2.Expires)"
            $pw1 = $null
        }
        Log "`n== Permission tests"
        $perm = OnDc {
            Import-Module ActiveDirectory
            $dn = (Get-ADComputer FS01).DistinguishedName
            $sec = (Get-Acl "AD:\$dn").Access | Where-Object { $_.IdentityReference -match 'RG-ServerAdmins' } | ForEach-Object { "$($_.ActiveDirectoryRights)" }
            $std = (Get-Acl "AD:\$dn").Access | Where-Object { $_.IdentityReference -match 'GG-AllStaff|Authenticated Users' } | ForEach-Object { "$($_.ActiveDirectoryRights)" }
            [pscustomobject]@{ ServerAdminsAces = @($sec).Count; AuthUsersWriteProps = @($std | Where-Object { $_ -match 'WriteProperty|GenericAll' }).Count } }
        T 'RG-ServerAdmins has delegated rights on FS01 computer object' ($perm.ServerAdminsAces -gt 0) "ACEs: $($perm.ServerAdminsAces)"
        T 'Authenticated Users / all staff have no write rights on computer objects' ($perm.AuthUsersWriteProps -eq 0) "write-capable ACEs: $($perm.AuthUsersWriteProps)"
        $jr = Get-LabCredential 'JemLab-User-jrivera'
        $deny = Invoke-Command -VMName DC01 -Credential $cred -ArgumentList $jr -ScriptBlock { param($c) Import-Module ActiveDirectory; try { $x = Get-ADComputer FS01 -Credential $c -Properties 'msLAPS-EncryptedPassword' -ErrorAction Stop; [bool]$x.'msLAPS-EncryptedPassword' } catch { $false } }
        T 'Standard user (jrivera) cannot read the encrypted password attribute' (-not $deny) "readable=$deny"
        Log "`nSUMMARY: $pass passed, $fail failed"
    }
    'Undo' {
        if (-not (Test-Path "$BackupDir\ou-sddl.json")) { throw "No saved OU security descriptors in $BackupDir; nothing to restore." }
        if ((Read-Host 'Type UNDO to unlink the LAPS GPOs and restore the saved OU permissions (the schema stays; LAPS-managed local passwords stay as set)') -cne 'UNDO') { Log 'Cancelled.'; return }
        $sd = Get-Content "$BackupDir\ou-sddl.json" -Raw | ConvertFrom-Json
        OnDc {
            param($a) Import-Module GroupPolicy; Import-Module ActiveDirectory
            foreach ($t in $a.t) { try { Remove-GPLink -Name $t.Gpo -Target $t.Ou -ErrorAction Stop | Out-Null; "unlinked $($t.Gpo)" } catch { "not linked: $($t.Gpo)" } }
            foreach ($s in $a.sd) { $acl = Get-Acl "AD:\$($s.Ou)"; $acl.SetSecurityDescriptorSddlForm($s.Sddl); Set-Acl "AD:\$($s.Ou)" $acl; "restored ACL on $($s.Ou)" }
        } @{ t = $Targets; sd = $sd } | ForEach-Object { Log $_ }
        Log 'Undo finished. Local passwords already rotated by LAPS stay as set: retrieve them with Get-LapsADPassword (Domain Admin) or reset with a domain-admin PowerShell Direct session.'
    }
}
Log "Log saved: $log"
