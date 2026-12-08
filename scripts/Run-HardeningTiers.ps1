# Adds the Tier 0 and Tier 1 admin groups (RG-Tier0-Admins, RG-ServerAdmins) to the deny-logon rights in
# JemLab-Workstation-Hardening, keeping the test group, then checks WIN11-01 and the audit policy on DC01.
# These restrictions apply to workstations only. The built-in Administrator is left out so remote administration works.
# Run Run-HardeningTest.ps1 first. Elevated PowerShell on the host; asks you to type TIERS.
#   pwsh -NoProfile -File C:\JemLab\scripts\Run-HardeningTiers.ps1       Log: C:\JemLab\logs\hardening-tiers-*.log
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
New-Item -ItemType Directory -Path C:\JemLab\logs -Force | Out-Null
$log = "C:\JemLab\logs\hardening-tiers-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$ErrorActionPreference = 'Stop'
try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Log "Tier hardening $(Get-Date -Format s) on $env:COMPUTERNAME (elevated: $isAdmin)"
    if (-not $isAdmin) { throw 'Not elevated.' }
    if ((Get-VM DC01).State -ne 'Running' -or (Get-VM WIN11-01).State -ne 'Running') { throw 'Both VMs must be running.' }
    if ((Read-Host 'Type TIERS to continue') -cne 'TIERS') { Log 'Cancelled. Nothing changed.'; return }
    $cred = Get-LabCredential 'JemLab-DomainAdmin'

    Log "`n== 1. Extend the deny list in the GPO (DC01)"
    $s = New-PSSession -VMName DC01 -Credential $cred
    try {
        $out = Invoke-Command -Session $s -ScriptBlock {
            $ErrorActionPreference = 'Stop'
            Import-Module ActiveDirectory, GroupPolicy
            $dn = (Get-ADDomain).DistinguishedName; $dom = (Get-ADDomain).DNSRoot
            $sids = 'RG-Test-DenyLogon', 'RG-Tier0-Admins', 'RG-ServerAdmins' | ForEach-Object { '*' + (Get-ADGroup $_).SID.Value }
            $list = (@('Guest') + $sids) -join ','
            $gpo = Get-GPO -Name 'JemLab-Workstation-Hardening'
            $gpt = "C:\Windows\SYSVOL\sysvol\$dom\Policies\{$($gpo.Id)}"
            $f = "$gpt\Machine\Microsoft\Windows NT\SecEdit\GptTmpl.inf"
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
SeDenyInteractiveLogonRight = __LIST__
SeDenyRemoteInteractiveLogonRight = __LIST__
'@ -replace '__LIST__', $list
            Set-Content -Path $f -Value $inf -Encoding Unicode
            $obj = Get-ADObject "CN={$($gpo.Id)},CN=Policies,CN=System,$dn" -Properties versionNumber
            $ver = [int]$obj.versionNumber + 1
            Set-ADObject $obj -Replace @{ versionNumber = $ver }
            Set-Content -Path "$gpt\GPT.INI" -Value "[General]`r`nVersion=$ver" -Encoding Ascii
            "Deny list now: Guest + RG-Test-DenyLogon + RG-Tier0-Admins + RG-ServerAdmins (GPO version $ver)"
            "Domain Admins/Administrator are NOT in the deny list."
            ($sids -join ';')
        }
        $out | Where-Object { $_ -notlike '`**' } | ForEach-Object { Log $_ }
        $sidList = (($out | Select-Object -Last 1) -split ';')
    }
    finally { Remove-PSSession $s }

    Log "`n== 2. Apply and verify on WIN11-01"
    $res = Invoke-Command -VMName WIN11-01 -Credential $cred -ArgumentList (, $sidList) -ScriptBlock {
        param($sids)
        $o = @()
        $o += 'gpupdate: ' + ((gpupdate /force 2>&1 | Out-String) -replace '\s+', ' ').Trim()
        $f = Join-Path $env:TEMP 'lab-sec.inf'
        secedit /export /cfg $f /areas USER_RIGHTS 2>&1 | Out-Null
        foreach ($r in 'SeDenyInteractiveLogonRight', 'SeDenyRemoteInteractiveLogonRight') {
            $line = (Select-String -Path $f -Pattern $r | ForEach-Object Line)
            $missing = @($sids | Where-Object { $line -notlike "*$_*" })
            $o += "$r : all 3 group SIDs present = $($missing.Count -eq 0)"
        }
        Remove-Item $f -ErrorAction SilentlyContinue
        $o += 'NETLOGON reachable: ' + (Test-Path '\\DC01.ad.jemlab.test\NETLOGON')
        $o += 'Remote administration as the built-in Administrator still works on this client (this very session).'
        $o
    }
    $res | ForEach-Object { Log $_ }

    Log "`n== 3. Regression logon tests (tuser01 still denied interactively; jrivera unaffected)"
    Log ((& pwsh -NoProfile -File C:\JemLab\scripts\Test-LabLogon.ps1 -Sam tuser01 -Client WIN11-01 2>&1 | Out-String).TrimEnd())
    Log ((& pwsh -NoProfile -File C:\JemLab\scripts\Test-LabLogon.ps1 -Sam jrivera -Client WIN11-01 2>&1 | Out-String).TrimEnd())
    Log "`nNOT tested here: a real Tier 0/Tier 1 admin account attempting a console logon on WIN11-01 (their credentials are not enrolled). The mechanism was proven with the test group."

    Log "`n== 4. Audit policy: all 11 subcategories on DC01"
    $aud = Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock {
        $subs = 'Credential Validation', 'Kerberos Authentication Service', 'Kerberos Service Ticket Operations', 'User Account Management', 'Computer Account Management', 'Security Group Management', 'Directory Service Changes', 'Logon', 'Special Logon', 'Audit Policy Change', 'Sensitive Privilege Use'
        foreach ($sub in $subs) {
            $l = (auditpol /get /subcategory:"$sub" 2>&1 | Select-String -Pattern '^\s+\S.*(Success|No Auditing|Failure)' | Select-Object -First 1).Line
            "{0,-40} {1}" -f $sub, (($l -replace '^\s+', '') -replace [regex]::Escape($sub), '').Trim()
        }
    }
    $aud | ForEach-Object { Log $_ }
    $bad = @($aud | Where-Object { $_ -notmatch 'Success and Failure' })
    Log $(if ($bad.Count -eq 0) { 'All 11 audit subcategories report Success and Failure.' } else { "$($bad.Count) subcategory(ies) NOT Success and Failure (see above)." })
}
catch { Log "ERROR: $($_.Exception.Message)" }
Log "`nLog saved: $log"
