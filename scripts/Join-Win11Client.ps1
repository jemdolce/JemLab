# Sets WIN11-01's static IP and DNS, joins it to ad.jemlab.test and verifies.
# Prompts for the client's local admin account and JEMLABAD\Administrator.
param([string]$VMName = 'WIN11-01', [string]$IP = '192.168.77.50', [string]$DnsIP = '192.168.77.10',
      [string]$Domain = 'ad.jemlab.test',
      [string]$OU = 'OU=Workstations,OU=Corp,OU=JemLab,DC=ad,DC=jemlab,DC=test')
$ErrorActionPreference = 'Stop'

$local = Get-Credential -Message "$VMName LOCAL admin account (created during Windows setup; use .\username)"
$dom   = Get-Credential -UserName 'JEMLABAD\Administrator' -Message 'Domain account allowed to join computers'

Write-Host "`n== 1. Network config + join ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $local -ArgumentList $IP, $DnsIP, $Domain, $OU, $VMName, $dom -ScriptBlock {
    param($ip, $dns, $domain, $ou, $newName, $domCred)
    $ErrorActionPreference = 'Stop'
    "Current name: $env:COMPUTERNAME"
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up'
    if (@($nic).Count -ne 1) { throw "Expected one Up adapter, found $(@($nic).Count)" }
    Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $ip -PrefixLength 24 | Out-Null
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $dns
    Start-Sleep -Seconds 5
    "DC reachable: " + (Test-Connection $dns -Count 2 -Quiet)
    "DNS resolves domain: " + [bool](Resolve-DnsName $domain -ErrorAction SilentlyContinue)
    "SRV records resolve: " + [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$domain" -Type SRV -ErrorAction SilentlyContinue)
    Add-Computer -DomainName $domain -Credential $domCred -OUPath $ou -NewName $newName -Restart -Force
}

Write-Host "`n== 2. Waiting for restart (up to 10 min) ==" -ForegroundColor Cyan
Start-Sleep -Seconds 45
$deadline = (Get-Date).AddMinutes(10); $up = $false
while ((Get-Date) -lt $deadline -and -not $up) {
    try { $up = Invoke-Command -VMName $VMName -Credential $local -ErrorAction Stop -ScriptBlock { $true } } catch { Start-Sleep -Seconds 15 }
}
if (-not $up) { throw 'Client did not come back in time; inspect the console.' }

Write-Host "`n== 3. Verify from the client ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $local -ScriptBlock {
    $cs = Get-CimInstance Win32_ComputerSystem
    "Name: $($cs.Name)  Domain: $($cs.Domain)  PartOfDomain: $($cs.PartOfDomain)"
    Get-NetIPConfiguration | Select-Object InterfaceAlias, @{n='IPv4';e={$_.IPv4Address.IPAddress}}, @{n='DNS';e={$_.DNSServer.ServerAddresses -join ','}} | Format-Table | Out-String
    "Secure channel: " + (Test-ComputerSecureChannel)
    nltest /dsgetdc:ad.jemlab.test 2>&1 | Select-Object -First 4 | Out-String
    gpupdate /force 2>&1 | Out-String
    "--- Applied computer GPOs"
    gpresult /r /scope computer 2>&1 | Select-String -Pattern 'Applied Group Policy Objects' -Context 0, 5 | Out-String
    "--- Firewall profiles / UAC / LLMNR from baseline GPO"
    Get-NetFirewallProfile | Select-Object Name, Enabled | Format-Table | Out-String
    (Get-ItemProperty 'HKLM:\Software\Policies\Microsoft\Windows NT\DNSClient' -Name EnableMulticast -ErrorAction SilentlyContinue).EnableMulticast
}

Write-Host "`n== 4. Verify computer object in AD ==" -ForegroundColor Cyan
Invoke-Command -VMName DC01 -Credential $dom -ArgumentList $VMName -ScriptBlock {
    param($n)
    Get-ADComputer $n -Properties OperatingSystem, DNSHostName | Select-Object Name, DNSHostName, OperatingSystem, DistinguishedName | Format-List | Out-String
}
Write-Host "`nDone. Review output above." -ForegroundColor Green
