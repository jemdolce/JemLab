# Joins DC02 to the domain, promotes it to a second domain controller with DNS, checks replication and points the two
# DCs' DNS at each other. Meant to run once on a new server; it has no "already promoted" check.
# Prompts for the DC02 local Administrator password and a new DSRM password; the domain credential comes from the vault.
# Needs C:\JemLab\logs.
#   pwsh -NoProfile -File C:\JemLab\scripts\Promote-DC02.ps1
param([string]$VMName = 'DC02', [string]$IP = '192.168.77.11', [string]$DnsIP = '192.168.77.10', [string]$Domain = 'ad.jemlab.test')
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$log = "C:\JemLab\logs\promote-$VMName-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
Start-Transcript -Path $log | Out-Null

$local = Get-Credential -UserName 'Administrator' -Message "$VMName LOCAL Administrator (set during Windows setup)"
$dom   = Get-LabCredential 'JemLab-DomainAdmin'
$dsrm1 = Read-Host 'Choose a DSRM (Directory Services Restore Mode) password for DC02' -AsSecureString
$dsrm2 = Read-Host 'Type it again' -AsSecureString
$p1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($dsrm1)
$p2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($dsrm2)
try {
    $a = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p1)
    $b = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p2)
    if ($a -cne $b -or $a.Length -lt 12) { throw 'DSRM passwords differ or are shorter than 12 characters. Nothing was changed.' }
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p1); [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p2)
    $a = $b = $null
}

function Wait-VM([pscredential]$c) {
    Start-Sleep -Seconds 45
    $deadline = (Get-Date).AddMinutes(12); $up = $false
    while ((Get-Date) -lt $deadline -and -not $up) { try { $up = Invoke-Command -VMName $VMName -Credential $c -ErrorAction Stop -ScriptBlock { $true } } catch { Start-Sleep -Seconds 15 } }
    if (-not $up) { throw "$VMName did not come back in time; inspect the console." }
}

Write-Host "`n== 1. Network + join ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $local -ArgumentList $IP, $DnsIP, $Domain, $VMName, $dom -ScriptBlock {
    param($ip, $dns, $domain, $newName, $domCred)
    $ErrorActionPreference = 'Stop'
    "Current name: $env:COMPUTERNAME"
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up'
    if (@($nic).Count -ne 1) { throw "Expected one Up adapter, found $(@($nic).Count)" }
    Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $ip -PrefixLength 24 | Out-Null
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $dns
    Start-Sleep -Seconds 5
    "DC01 reachable: " + (Test-Connection $dns -Count 2 -Quiet)
    "SRV records resolve: " + [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$domain" -Type SRV -ErrorAction SilentlyContinue)
    Add-Computer -DomainName $domain -Credential $domCred -NewName $newName -Restart -Force
}
Wait-VM $dom

Write-Host "`n== 2. Install AD DS and promote ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $dom -ArgumentList $dom, $dsrm1, $Domain -ScriptBlock {
    param($domCred, $dsrm, $domain)
    $ErrorActionPreference = 'Stop'
    "Joined: " + (Get-CimInstance Win32_ComputerSystem).Domain
    Install-WindowsFeature AD-Domain-Services -IncludeManagementTools | Select-Object Success, RestartNeeded | Format-Table | Out-String
    Import-Module ADDSDeployment
    Install-ADDSDomainController -DomainName $domain -Credential $domCred -InstallDns:$true -SiteName 'Default-First-Site-Name' `
        -SafeModeAdministratorPassword $dsrm -NoRebootOnCompletion:$false -Force:$true
} -ErrorAction SilentlyContinue   # the session drops when promotion restarts the server
Wait-VM $dom

Write-Host "`n== 3. Verify replication and health ==" -ForegroundColor Cyan
Start-Sleep -Seconds 90
foreach ($vm in 'DC01', $VMName) {
    Write-Host "--- $vm"
    Invoke-Command -VMName $vm -Credential $dom -ScriptBlock {
        "Domain controllers: " + ((Get-ADDomainController -Filter * | ForEach-Object { "$($_.Name) ($($_.IPv4Address))" }) -join ', ')
        'Services: ' + ((Get-Service NTDS, ADWS, DNS, Netlogon, KDC, DFSR | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ' ')
        'SYSVOL/NETLOGON: ' + ((Get-SmbShare | Where-Object Name -in 'SYSVOL', 'NETLOGON' | ForEach-Object Name) -join ',')
        repadmin /replsummary 2>&1 | Out-String
        'dcdiag /q: [' + ((dcdiag /q 2>&1 | Out-String).Trim()) + ']'
    }
}
Write-Host "`n== 4. DNS: each DC lists the other first, itself second ==" -ForegroundColor Cyan
foreach ($pair in @(@('DC01', '192.168.77.11', '127.0.0.1'), @($VMName, '192.168.77.10', '127.0.0.1'))) {
    Invoke-Command -VMName $pair[0] -Credential $dom -ArgumentList $pair[1], $pair[2] -ScriptBlock {
        param($other, $self)
        $nic = Get-NetAdapter | Where-Object Status -eq 'Up'
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $other, $self
        "$env:COMPUTERNAME DNS: " + ((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).ServerAddresses -join ', ')
    }
}
Write-Host "`nDone. Log: $log" -ForegroundColor Green
Stop-Transcript | Out-Null
