# Creates the GPO JemLab-Workstation-Hardening on the Workstations OU: SMB client signing required, removable-storage
# write deny, and a deny-logon right for a disposable test group (RG-Test-DenyLogon, member tuser01, which must
# already exist). The link is disabled if NETLOGON becomes unreachable from WIN11-01.
# Warning: this writes the GPO's whole user-rights list. Re-running it after Run-HardeningTiers.ps1 removes the tier
# groups from the deny list until that script is run again.
# Elevated PowerShell on the host; asks you to type HARDEN.  Log: C:\JemLab\logs\hardening-*.log
#   pwsh -NoProfile -File C:\JemLab\scripts\Run-HardeningTest.ps1
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
New-Item -ItemType Directory -Path C:\JemLab\logs -Force | Out-Null
$log = "C:\JemLab\logs\hardening-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$ErrorActionPreference = 'Stop'
try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Log "Hardening test $(Get-Date -Format s) on $env:COMPUTERNAME (elevated: $isAdmin)"
    if (-not $isAdmin) { throw 'Not elevated.' }
    if ((Get-VM DC01).State -ne 'Running' -or (Get-VM WIN11-01).State -ne 'Running') { throw 'Both VMs must be running.' }
    if ((Read-Host 'Type HARDEN to continue') -cne 'HARDEN') { Log 'Cancelled. Nothing changed.'; return }
    $cred = Get-LabCredential 'JemLab-DomainAdmin'

    Log "`n== 1. Create test group, GPO, settings and link (DC01)"
    $s = New-PSSession -VMName DC01 -Credential $cred
    try {
        $gid = Invoke-Command -Session $s -ScriptBlock {
            $ErrorActionPreference = 'Stop'
            Import-Module ActiveDirectory, GroupPolicy
            $dn = (Get-ADDomain).DistinguishedName; $dom = (Get-ADDomain).DNSRoot
            if (-not (Get-ADGroup -Filter "SamAccountName -eq 'RG-Test-DenyLogon'")) {
                New-ADGroup -Name 'RG-Test-DenyLogon' -SamAccountName 'RG-Test-DenyLogon' -GroupScope Global -GroupCategory Security `
                    -Path "OU=Roles,OU=Groups,OU=Corp,OU=JemLab,$dn" -Description 'DISPOSABLE: proves the logon-deny GPO mechanism (member: tuser01)'
                "created group RG-Test-DenyLogon"
            }
            if (@(Get-ADGroupMember 'RG-Test-DenyLogon' | Where-Object SamAccountName -eq 'tuser01').Count -eq 0) { Add-ADGroupMember 'RG-Test-DenyLogon' -Members tuser01; "added tuser01 to RG-Test-DenyLogon" }
            $sid = (Get-ADGroup 'RG-Test-DenyLogon').SID.Value

            $n = 'JemLab-Workstation-Hardening'
            if (-not (Get-GPO -Name $n -ErrorAction SilentlyContinue)) {
                New-GPO -Name $n -Comment 'Hardening: SMB signing required, removable-storage write deny, logon-deny right for test group. Link disabled if NETLOGON becomes unreachable.' | Out-Null
                "created GPO $n"
            }
            # deny write to removable disks (policy key)
            Set-GPRegistryValue -Name $n -Key 'HKLM\Software\Policies\Microsoft\Windows\RemovableStorageDevices\{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}' -ValueName Deny_Write -Type DWord -Value 1 | Out-Null

            $gpo = Get-GPO -Name $n
            $gpt = "C:\Windows\SYSVOL\sysvol\$dom\Policies\{$($gpo.Id)}"
            $dir = "$gpt\Machine\Microsoft\Windows NT\SecEdit"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $inf = @'
[Unicode]
Unicode=yes
[Version]
signature="$CHICAGO$"
Revision=1
[Registry Values]
MACHINE\System\CurrentControlSet\Services\LanmanWorkstation\Parameters\RequireSecuritySignature=4,1
MACHINE\System\CurrentControlSet\Services\LanmanWorkstation\Parameters\EnableSecuritySignature=4,1
[Privilege Rights]
SeDenyInteractiveLogonRight = Guest,*__SID__
SeDenyRemoteInteractiveLogonRight = Guest,*__SID__
'@ -replace '__SID__', $sid
            Set-Content -Path "$dir\GptTmpl.inf" -Value $inf -Encoding Unicode

            # A hand-written GptTmpl.inf only applies if the Security Settings extension is registered on the GPO and the version is raised
            $obj = Get-ADObject "CN={$($gpo.Id)},CN=Policies,CN=System,$dn" -Properties versionNumber, gPCMachineExtensionNames
            $groups = @(); if ($obj.gPCMachineExtensionNames) { $groups = @([regex]::Matches($obj.gPCMachineExtensionNames, '\[(.*?)\]') | ForEach-Object { $_.Groups[1].Value }) }
            $sec = '{827D319E-6EAC-11D2-A4EA-00C04F79F83A}{803E14A0-B4FB-11D0-A0D0-00A0C90F574B}'
            if (-not ($groups | Where-Object { $_ -like '{827D319E-6EAC-11D2-A4EA-00C04F79F83A}*' })) { $groups += $sec }
            $ext = ($groups | Sort-Object { $_.Substring(0, 38).ToUpper() } | ForEach-Object { "[$_]" }) -join ''
            $ver = [int]$obj.versionNumber + 1
            Set-ADObject $obj -Replace @{ versionNumber = $ver; gPCMachineExtensionNames = $ext }
            Set-Content -Path "$gpt\GPT.INI" -Value "[General]`r`nVersion=$ver" -Encoding Ascii

            $target = "OU=Workstations,OU=Corp,OU=JemLab,$dn"
            if (((Get-GPInheritance -Target $target).GpoLinks | ForEach-Object DisplayName) -notcontains $n) { New-GPLink -Name $n -Target $target -LinkEnabled Yes | Out-Null; "linked $n -> $target" }
            "GPO version now $ver; test group SID $sid"
            $sid
        }
        $gid | Where-Object { $_ -notmatch '^S-1-5' } | ForEach-Object { Log $_ }
        $testSid = ($gid | Where-Object { $_ -match '^S-1-5' } | Select-Object -Last 1)
    }
    finally { Remove-PSSession $s }

    Log "`n== 2. Apply and verify on WIN11-01"
    $res = Invoke-Command -VMName WIN11-01 -Credential $cred -ArgumentList $testSid -ScriptBlock {
        param($sid)
        $o = @()
        $o += 'gpupdate: ' + ((gpupdate /force 2>&1 | Out-String) -replace '\s+', ' ').Trim()
        $o += 'Applied computer GPOs: ' + ((gpresult /scope computer /r 2>&1 | Select-String 'Applied Group Policy Objects' -Context 0, 6 | Out-String) -replace '\s+', ' ').Trim()
        $o += 'SMB client RequireSecuritySignature = ' + (Get-SmbClientConfiguration).RequireSecuritySignature
        $o += 'Removable disk Deny_Write = ' + (Get-ItemProperty 'HKLM:\Software\Policies\Microsoft\Windows\RemovableStorageDevices\{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}' -ErrorAction SilentlyContinue).Deny_Write
        $f = Join-Path $env:TEMP 'lab-sec.inf'
        secedit /export /cfg $f /areas USER_RIGHTS 2>&1 | Out-Null
        $line = (Select-String -Path $f -Pattern 'SeDenyInteractiveLogonRight' | ForEach-Object Line)
        Remove-Item $f -ErrorAction SilentlyContinue
        $o += "SeDenyInteractiveLogonRight = $line   (contains test group SID: $($line -like "*$sid*"))"
        $o += 'NETLOGON reachable from client (signing required): ' + (Test-Path '\\DC01.ad.jemlab.test\NETLOGON')
        $o += 'SYSVOL reachable from client: ' + (Test-Path '\\DC01.ad.jemlab.test\SYSVOL')
        $o
    }
    $res | ForEach-Object { Log $_ }
    if ($res -match 'NETLOGON reachable from client \(signing required\): False') {
        Log 'PROBLEM: NETLOGON unreachable after hardening. Disabling the GPO link and refreshing the client.'
        Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock { Set-GPLink -Name 'JemLab-Workstation-Hardening' -Target "OU=Workstations,OU=Corp,OU=JemLab,$((Get-ADDomain).DistinguishedName)" -LinkEnabled No | Out-Null }
        Invoke-Command -VMName WIN11-01 -Credential $cred -ScriptBlock { gpupdate /force | Out-Null }
    }

    Log "`n== 3. Logon tests"
    Log "tuser01 (member of the deny group): expect interactive FAILED (1385 = logon type not granted), network SUCCESS"
    Log ((& pwsh -NoProfile -File C:\JemLab\scripts\Test-LabLogon.ps1 -Sam tuser01 -Client WIN11-01 2>&1 | Out-String).TrimEnd())
    Log "`njrivera (control, not in the group): expect both SUCCESS"
    Log ((& pwsh -NoProfile -File C:\JemLab\scripts\Test-LabLogon.ps1 -Sam jrivera -Client WIN11-01 2>&1 | Out-String).TrimEnd())
    Log "`nTo undo everything: Set-GPLink -Name JemLab-Workstation-Hardening -Target <Workstations OU> -LinkEnabled No, then gpupdate /force on the client."
}
catch { Log "ERROR: $($_.Exception.Message)" }
Log "`nLog saved: $log"
