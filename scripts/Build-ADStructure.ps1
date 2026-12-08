# Builds the JemLab AD structure on DC01 over PowerShell Direct (run from the Hyper-V host): OUs, groups, users,
# admin accounts, password policies, helpdesk delegation and GPOs. Re-runnable: creates objects only if missing,
# re-applies settings and deletes nothing. Enabling the AD Recycle Bin cannot be undone.
# Prompts for the DC01 credential and two initial passwords (users 12+ characters, admin accounts 15+).
# It does not set tier logon restrictions (see Run-HardeningTiers.ps1) or add anyone to Protected Users.
param([string]$VMName = 'DC01')
$ErrorActionPreference = 'Stop'

function Read-NewPassword([string]$Label, [int]$MinLen) {
    $p1 = Read-Host -AsSecureString "$Label (min $MinLen chars, upper/lower/digit/symbol)"
    $p2 = Read-Host -AsSecureString "Confirm $Label"
    $b1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1)
    $b2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2)
    try {
        $t1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b1)
        $t2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b2)
        if ($t1 -cne $t2) { throw "$Label entries do not match." }
        $classes = @('[a-z]', '[A-Z]', '\d', '[^a-zA-Z0-9]') | Where-Object { $t1 -cmatch $_ }
        if ($t1.Length -lt $MinLen -or @($classes).Count -lt 4) { throw "$Label must be >= $MinLen chars with upper, lower, digit and symbol." }
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b1); [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b2)
        $t1 = $null; $t2 = $null
    }
    return $p1
}

$cred    = Get-Credential -UserName 'JEMLABAD\Administrator' -Message "$VMName domain Administrator"
$userPw  = Read-NewPassword 'Initial password for the 24 standard users' 12
$adminPw = Read-NewPassword 'Initial password for the 3 adm- admin accounts' 15

$s = New-PSSession -VMName $VMName -Credential $cred
try {
    Invoke-Command -Session $s -ArgumentList $userPw, $adminPw -ScriptBlock {
        param($u, $a) $global:UserPw = $u; $global:AdminPw = $a
    }

    Write-Host "`n== 0. Prerequisites + AD Recycle Bin ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        Import-Module ActiveDirectory
        if (-not (Get-Command New-GPO -ErrorAction SilentlyContinue)) { Install-WindowsFeature GPMC | Out-Null }
        Import-Module GroupPolicy
        $global:DN  = (Get-ADDomain).DistinguishedName
        $global:Dom = (Get-ADDomain).DNSRoot
        $global:NB  = (Get-ADDomain).NetBIOSName
        function global:Ensure-OU($Name, $Path) {
            $dn = "OU=$Name,$Path"
            if (-not (Get-ADOrganizationalUnit -Filter "distinguishedName -eq '$dn'" -ErrorAction SilentlyContinue)) {
                New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true; "  + OU $dn"
            }
        }
        function global:Ensure-Group($Name, $Scope, $Path, $Desc) {
            if (-not (Get-ADGroup -Filter "SamAccountName -eq '$Name'")) {
                New-ADGroup -Name $Name -SamAccountName $Name -GroupScope $Scope -GroupCategory Security -Path $Path -Description $Desc; "  + group $Name ($Scope)"
            }
        }
        function global:Ensure-Member($Group, $Members) {
            $cur = @(Get-ADGroupMember $Group | ForEach-Object SamAccountName)
            foreach ($m in $Members) { if ($cur -notcontains $m) { Add-ADGroupMember $Group -Members $m; "  + $m -> $Group" } }
        }
        $rb = Get-ADOptionalFeature -Filter "name -eq 'Recycle Bin Feature'"
        if ($rb.EnabledScopes.Count -eq 0) {
            Enable-ADOptionalFeature 'Recycle Bin Feature' -Scope ForestOrConfigurationSet -Target $global:Dom -Confirm:$false
            "  + AD Recycle Bin enabled (irreversible)"
        } else { "  AD Recycle Bin already enabled" }
    }

    Write-Host "`n== 1. OU hierarchy ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        Ensure-OU 'JemLab' $DN
        $root = "OU=JemLab,$DN"
        'Admin', 'Corp', 'ServiceAccounts', 'Quarantine' | ForEach-Object { Ensure-OU $_ $root }
        'Tier0', 'Tier1', 'Tier2', 'Groups' | ForEach-Object { Ensure-OU $_ "OU=Admin,$root" }
        'Users', 'Groups', 'Workstations', 'Servers' | ForEach-Object { Ensure-OU $_ "OU=Corp,$root" }
        'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Executive' | ForEach-Object { Ensure-OU $_ "OU=Users,OU=Corp,$root" }
        'Roles', 'Resources' | ForEach-Object { Ensure-OU $_ "OU=Groups,OU=Corp,$root" }
    }

    Write-Host "`n== 2. Groups (AGDLP) ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $root   = "OU=JemLab,$DN"
        $roles  = "OU=Roles,OU=Groups,OU=Corp,$root"
        $res    = "OU=Resources,OU=Groups,OU=Corp,$root"
        $admGrp = "OU=Groups,OU=Admin,$root"
        $depts  = 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Executive'
        foreach ($d in $depts) { Ensure-Group "GG-Dept-$d" Global $roles "Members of the $d department" }
        Ensure-Group 'GG-AllStaff'      Global $roles 'All departments (nested dept groups) for shared ACLs'
        Ensure-Group 'GG-PSO-Standard'  Global $roles 'Direct members: standard users. Target of PSO-Standard'
        Ensure-Group 'GG-PSO-Admin'     Global $admGrp 'Direct members: adm- accounts. Target of PSO-Admin'
        Ensure-Group 'RG-Helpdesk'      Global $admGrp 'Role: reset passwords/unlock on Corp\Users only'
        Ensure-Group 'RG-ServerAdmins'  Global $admGrp 'Role: Tier 1 server administration (server rights are assigned by Group Policy)'
        Ensure-Group 'RG-Tier0-Admins'  Global $admGrp 'Role: Tier 0 (nested in Domain Admins)'
        foreach ($sh in 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Shared') {
            Ensure-Group "DL-FS-$sh-RW" DomainLocal $res "Read/write on the $sh file share (AGDLP)"
            Ensure-Group "DL-FS-$sh-RO" DomainLocal $res "Read-only on the $sh file share (AGDLP)"
        }
        # A (accounts) -> G (global dept groups) -> DL (resource groups) -> P (permissions applied later on shares)
        Ensure-Member 'GG-AllStaff' ($depts | ForEach-Object { "GG-Dept-$_" })
        foreach ($d in 'IT', 'HR', 'Finance', 'Sales', 'Engineering') { Ensure-Member "DL-FS-$d-RW" @("GG-Dept-$d") }
        Ensure-Member 'DL-FS-Finance-RO' @('GG-Dept-Executive')
        Ensure-Member 'DL-FS-Sales-RO'   @('GG-Dept-Executive')
        Ensure-Member 'DL-FS-Shared-RW'  @('GG-AllStaff')
    }

    Write-Host "`n== 3. Standard users (24) ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $people = @(
            @('Jordan','Rivera','IT','Systems Administrator'), @('Priya','Nair','IT','Network Engineer'),
            @('Marcus','Webb','IT','Helpdesk Analyst'),        @('Elena','Petrova','IT','Security Analyst'),
            @('Hannah','Brooks','HR','HR Manager'),            @('Omar','Haddad','HR','Recruiter'),
            @('Lena','Fischer','HR','HR Generalist'),          @('Samuel','Okafor','HR','Benefits Coordinator'),
            @('Grace','Liu','Finance','Finance Manager'),      @('Daniel','Moreno','Finance','Accountant'),
            @('Aisha','Khan','Finance','Payroll Specialist'),  @('Peter','Novak','Finance','Financial Analyst'),
            @('Carlos','Mendes','Sales','Sales Manager'),      @('Sofia','Rossi','Sales','Account Executive'),
            @('Tyler','Grant','Sales','Sales Representative'), @('Mei','Tanaka','Sales','Sales Operations'),
            @('Noah','Bennett','Engineering','Engineering Manager'), @('Ananya','Rao','Engineering','Software Engineer'),
            @('Lucas','Meyer','Engineering','DevOps Engineer'), @('Zoe','Carter','Engineering','QA Engineer'),
            @('Victoria','Hale','Executive','Chief Executive Officer'), @('Henry','Osei','Executive','Chief Financial Officer'),
            @('Isabel','Cruz','Executive','Chief Operating Officer'),  @('Ethan','Walsh','Executive','Executive Assistant'))
        foreach ($p in $people) {
            $g, $sn, $d, $title = $p
            $sam = ($g.Substring(0, 1) + $sn).ToLower()
            if (-not (Get-ADUser -Filter "SamAccountName -eq '$sam'")) {
                New-ADUser -Name "$g $sn" -GivenName $g -Surname $sn -DisplayName "$g $sn" -SamAccountName $sam `
                    -UserPrincipalName "$sam@$Dom" -Department $d -Title $title -Company 'JemLab' `
                    -Path "OU=$d,OU=Users,OU=Corp,OU=JemLab,$DN" -AccountPassword $UserPw `
                    -ChangePasswordAtLogon $true -Enabled $true
                "  + $sam ($d)"
            }
            Ensure-Member "GG-Dept-$d" @($sam)
            Ensure-Member 'GG-PSO-Standard' @($sam)
        }
    }

    Write-Host "`n== 4. Admin accounts (separate, tiered) ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $admins = @(
            @{ Sam='adm-jrivera'; Name='Jordan Rivera (Tier0 admin)';    Tier='Tier0'; Role='RG-Tier0-Admins' },
            @{ Sam='adm-pnair';   Name='Priya Nair (Tier1 server admin)'; Tier='Tier1'; Role='RG-ServerAdmins' },
            @{ Sam='adm-mwebb';   Name='Marcus Webb (Tier2 helpdesk)';    Tier='Tier2'; Role='RG-Helpdesk' })
        foreach ($a in $admins) {
            if (-not (Get-ADUser -Filter "SamAccountName -eq '$($a.Sam)'")) {
                # Create before joining GG-PSO-Admin, so the initial password is checked only against the domain default policy
                New-ADUser -Name $a.Name -DisplayName $a.Name -SamAccountName $a.Sam -UserPrincipalName "$($a.Sam)@$Dom" `
                    -Description "Administrative account - $($a.Tier). Do not use for email/web." `
                    -Path "OU=$($a.Tier),OU=Admin,OU=JemLab,$DN" -AccountPassword $AdminPw `
                    -ChangePasswordAtLogon $true -Enabled $true -AccountNotDelegated $true
                "  + $($a.Sam) ($($a.Tier))"
            }
            Ensure-Member $a.Role @($a.Sam)
            Ensure-Member 'GG-PSO-Admin' @($a.Sam)
        }
        Ensure-Member 'Domain Admins' @('RG-Tier0-Admins')
        "  Protected Users: NOT populated yet (compatibility to be tested with a domain client first)."
    }

    Write-Host "`n== 5. Fine-grained password policies ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        if (-not (Get-ADFineGrainedPasswordPolicy -Filter "Name -eq 'PSO-Admin'")) {
            New-ADFineGrainedPasswordPolicy -Name 'PSO-Admin' -Precedence 10 -MinPasswordLength 15 -ComplexityEnabled $true `
                -PasswordHistoryCount 24 -ReversibleEncryptionEnabled $false -MinPasswordAge '1.00:00:00' -MaxPasswordAge '60.00:00:00' `
                -LockoutThreshold 5 -LockoutObservationWindow '00:30:00' -LockoutDuration '00:30:00' -ProtectedFromAccidentalDeletion $true
            "  + PSO-Admin"
        }
        if (-not (Get-ADFineGrainedPasswordPolicy -Filter "Name -eq 'PSO-Standard'")) {
            New-ADFineGrainedPasswordPolicy -Name 'PSO-Standard' -Precedence 20 -MinPasswordLength 12 -ComplexityEnabled $true `
                -PasswordHistoryCount 24 -ReversibleEncryptionEnabled $false -MinPasswordAge '1.00:00:00' -MaxPasswordAge '90.00:00:00' `
                -LockoutThreshold 5 -LockoutObservationWindow '00:15:00' -LockoutDuration '00:15:00' -ProtectedFromAccidentalDeletion $true
            "  + PSO-Standard"
        }
        Add-ADFineGrainedPasswordPolicySubject 'PSO-Admin'    -Subjects 'GG-PSO-Admin'
        Add-ADFineGrainedPasswordPolicySubject 'PSO-Standard' -Subjects 'GG-PSO-Standard'
    }

    Write-Host "`n== 6. Helpdesk delegation (Corp\Users only) ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $ou = "OU=Users,OU=Corp,OU=JemLab,$DN"
        $out = & dsacls $ou /I:S /G "$NB\RG-Helpdesk:CA;Reset Password;user" "$NB\RG-Helpdesk:RPWP;lockoutTime;user" "$NB\RG-Helpdesk:RPWP;pwdLastSet;user" 2>&1
        if ($LASTEXITCODE -ne 0) { $out | Out-String; throw 'dsacls failed' }
        "  Delegated Reset Password + unlock to RG-Helpdesk on $ou (user objects, inherited to dept OUs)"
    }

    Write-Host "`n== 7. GPOs ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        function global:Ensure-GPO($Name, $Comment) {
            if (-not (Get-GPO -Name $Name -ErrorAction SilentlyContinue)) { New-GPO -Name $Name -Comment $Comment | Out-Null; "  + GPO $Name" }
        }
        function global:Ensure-Link($Name, $Target) {
            $links = (Get-GPInheritance -Target $Target).GpoLinks | ForEach-Object DisplayName
            if ($links -notcontains $Name) { New-GPLink -Name $Name -Target $Target -LinkEnabled Yes | Out-Null; "  + linked $Name -> $Target" }
        }
        function global:Set-Reg($Gpo, $Key, $Name, $Type, $Value) { Set-GPRegistryValue -Name $Gpo -Key $Key -ValueName $Name -Type $Type -Value $Value | Out-Null }
        $root = "OU=JemLab,$DN"
        $fw = 'HKLM\Software\Policies\Microsoft\WindowsFirewall'
        $uac = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'

        # Workstation baseline: low-risk settings only
        $n = 'JemLab-Workstation-Baseline'
        Ensure-GPO $n 'Low-risk: firewall on (all profiles), UAC admin prompt on secure desktop, 15-min machine lock, LLMNR off. Disruptive items deferred.'
        foreach ($p in 'DomainProfile', 'StandardProfile', 'PublicProfile') { Set-Reg $n "$fw\$p" EnableFirewall DWord 1 }
        Set-Reg $n $uac EnableLUA DWord 1
        Set-Reg $n $uac ConsentPromptBehaviorAdmin DWord 2
        Set-Reg $n $uac InactivityTimeoutSecs DWord 900
        Set-Reg $n 'HKLM\Software\Policies\Microsoft\Windows NT\DNSClient' EnableMulticast DWord 0
        Ensure-Link $n "OU=Workstations,OU=Corp,$root"

        # Server baseline
        $n = 'JemLab-Server-Baseline'
        Ensure-GPO $n 'Low-risk: firewall on, UAC, LLMNR off. SMB signing requirement and RG-ServerAdmins local admin mapping deferred.'
        foreach ($p in 'DomainProfile', 'StandardProfile', 'PublicProfile') { Set-Reg $n "$fw\$p" EnableFirewall DWord 1 }
        Set-Reg $n $uac EnableLUA DWord 1
        Set-Reg $n $uac ConsentPromptBehaviorAdmin DWord 2
        Set-Reg $n 'HKLM\Software\Policies\Microsoft\Windows NT\DNSClient' EnableMulticast DWord 0
        Ensure-Link $n "OU=Servers,OU=Corp,$root"

        # User baseline: password-protected screensaver
        $n = 'JemLab-User-Baseline'
        Ensure-GPO $n 'Low-risk: password-protected screensaver at 15 min. Removable-storage write deny deferred.'
        $ds = 'HKCU\Software\Policies\Microsoft\Windows\Control Panel\Desktop'
        Set-Reg $n $ds ScreenSaveActive String '1'
        Set-Reg $n $ds ScreenSaverIsSecure String '1'
        Set-Reg $n $ds ScreenSaveTimeOut String '900'
        Ensure-Link $n "OU=Users,OU=Corp,$root"

        # Admin restrictions: intentionally empty and unlinked placeholder
        $n = 'JemLab-Admin-Restrictions'
        Ensure-GPO $n 'PLACEHOLDER - intentionally empty and unlinked. Tier logon-deny rights to be added and tested with a domain client before linking to OU=Admin.'

        # DC audit: advanced audit policy written as audit.csv in SYSVOL, then the GPO version and extension are updated
        $n = 'JemLab-DC-Audit'
        Ensure-GPO $n 'Advanced audit policy for domain controllers (success+failure on identity, account and policy events).'
        $gpo = Get-GPO -Name $n
        $gpt = "C:\Windows\SYSVOL\sysvol\$Dom\Policies\{$($gpo.Id)}"
        $dir = "$gpt\Machine\Microsoft\Windows NT\Audit"
        $csv = "$dir\audit.csv"
        if (-not (Test-Path $csv)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $rows = @(
              @('Audit Credential Validation','{0CCE923F-69AE-11D9-BED3-505054503030}'),
              @('Audit Kerberos Authentication Service','{0CCE9242-69AE-11D9-BED3-505054503030}'),
              @('Audit Kerberos Service Ticket Operations','{0CCE9240-69AE-11D9-BED3-505054503030}'),
              @('Audit User Account Management','{0CCE9235-69AE-11D9-BED3-505054503030}'),
              @('Audit Computer Account Management','{0CCE9236-69AE-11D9-BED3-505054503030}'),
              @('Audit Security Group Management','{0CCE9237-69AE-11D9-BED3-505054503030}'),
              @('Audit Directory Service Changes','{0CCE923C-69AE-11D9-BED3-505054503030}'),
              @('Audit Logon','{0CCE9215-69AE-11D9-BED3-505054503030}'),
              @('Audit Special Logon','{0CCE921B-69AE-11D9-BED3-505054503030}'),
              @('Audit Audit Policy Change','{0CCE922F-69AE-11D9-BED3-505054503030}'),
              @('Audit Sensitive Privilege Use','{0CCE9228-69AE-11D9-BED3-505054503030}'))
            $lines = @('Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting,Setting Value')
            foreach ($r in $rows) { $lines += ",System,$($r[0]),$($r[1]),Success and Failure,,3" }
            Set-Content -Path $csv -Value $lines -Encoding Ascii
            $obj = Get-ADObject "CN={$($gpo.Id)},CN=Policies,CN=System,$DN" -Properties versionNumber, gPCMachineExtensionNames
            $ver = [int]$obj.versionNumber + 1
            $ext = '[{F3CCC681-B74C-4060-9F26-CD84525DCA2A}{0F3F3735-573D-9804-99E4-AB2A69BA5FD4}]'
            if ($obj.gPCMachineExtensionNames -and $obj.gPCMachineExtensionNames -notlike "*F3CCC681*") { $ext = $obj.gPCMachineExtensionNames + $ext }
            elseif ($obj.gPCMachineExtensionNames) { $ext = $obj.gPCMachineExtensionNames }
            Set-ADObject $obj -Replace @{ versionNumber = $ver; gPCMachineExtensionNames = $ext }
            Set-Content -Path "$gpt\GPT.INI" -Value "[General]`r`nVersion=$ver" -Encoding Ascii
            "  + audit.csv written (GPO version $ver)"
        }
        Ensure-Link $n "OU=Domain Controllers,$DN"
    }

    Write-Host "`n== 8. Verification ==" -ForegroundColor Cyan
    Invoke-Command -Session $s -ScriptBlock {
        $root = "OU=JemLab,$DN"
        "--- Recycle Bin enabled scopes: " + ((Get-ADOptionalFeature -Filter "name -eq 'Recycle Bin Feature'").EnabledScopes.Count)
        "--- OUs under JemLab: " + @(Get-ADOrganizationalUnit -SearchBase $root -Filter *).Count + " (incl. root)"
        "--- Users per OU"
        Get-ADUser -SearchBase "OU=Users,OU=Corp,$root" -Filter * | Group-Object { ($_.DistinguishedName -split ',')[1] } | Select-Object Name, Count | Format-Table | Out-String
        "--- Admin accounts"
        Get-ADUser -SearchBase "OU=Admin,$root" -Filter * -Properties AccountNotDelegated, MemberOf |
            Select-Object SamAccountName, Enabled, AccountNotDelegated, @{n='Groups';e={($_.MemberOf | ForEach-Object { ($_ -split ',')[0] -replace 'CN=' }) -join ', '}} | Format-Table -Wrap | Out-String
        "--- Domain Admins members"; (Get-ADGroupMember 'Domain Admins' | ForEach-Object SamAccountName) -join ', '
        "--- Protected Users members: " + @(Get-ADGroupMember 'Protected Users').Count
        "--- Group sizes"
        Get-ADGroup -SearchBase $root -Filter * | ForEach-Object { [pscustomobject]@{ Group = $_.Name; Scope = $_.GroupScope; Members = @(Get-ADGroupMember $_).Count } } | Format-Table | Out-String
        "--- PSOs"
        Get-ADFineGrainedPasswordPolicy -Filter * | Select-Object Name, Precedence, MinPasswordLength, LockoutThreshold, @{n='Subjects';e={($_.AppliesTo | ForEach-Object { ($_ -split ',')[0] -replace 'CN=' }) -join ','}} | Format-Table | Out-String
        "--- Resultant PSO (blank = falls back to Default Domain Policy)"
        foreach ($u in 'jrivera', 'hbrooks', 'adm-jrivera', 'adm-mwebb', 'Administrator', 'krbtgt') {
            $r = Get-ADUserResultantPasswordPolicy -Identity $u
            "{0,-14} -> {1}" -f $u, $(if ($r) { $r.Name } else { '(none: Default Domain Policy)' })
        }
        "--- Delegation: ACEs for RG-Helpdesk"
        foreach ($t in "OU=Users,OU=Corp,$root", "OU=IT,OU=Users,OU=Corp,$root", "OU=Admin,$root", "OU=Tier0,OU=Admin,$root", $DN) {
            $n = @((Get-Acl "AD:$t").Access | Where-Object { $_.IdentityReference -like '*RG-Helpdesk' }).Count
            "{0,-70} helpdesk ACEs: {1}" -f $t, $n
        }
        "--- GPOs and links"
        foreach ($g in Get-GPO -All | Where-Object DisplayName -like 'JemLab-*') {
            $links = (Get-ADOrganizationalUnit -Filter * -SearchBase $DN -Properties gPLink | Where-Object { $_.gPLink -like "*$($g.Id)*" } | ForEach-Object DistinguishedName) -join '; '
            "{0,-30} status={1,-14} links={2}" -f $g.DisplayName, $g.GpoStatus, $(if ($links) { $links } else { '(none)' })
        }
        "--- Applying DC audit GPO and checking effective audit policy"
        gpupdate /force 2>&1 | Out-String
        auditpol /get /subcategory:"Credential Validation","Logon","Security Group Management","Directory Service Changes" 2>&1 | Out-String
    }
    Write-Host "`nBuild complete. Review output above." -ForegroundColor Green
}
finally {
    if ($s) { Remove-PSSession $s }
}
