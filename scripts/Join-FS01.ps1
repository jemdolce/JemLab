# Sets FS01's static IP and DNS, joins it to ad.jemlab.test in the Servers OU and verifies.
# Prompts for the FS01 local Administrator password; the domain credential comes from the vault.
# Needs C:\JemLab\logs.
#   pwsh -NoProfile -File C:\JemLab\scripts\Join-FS01.ps1
param([string]$VMName = 'FS01', [string]$IP = '192.168.77.20', [string]$DnsIP = '192.168.77.10',
      [string]$Domain = 'ad.jemlab.test',
      [string]$OU = 'OU=Servers,OU=Corp,OU=JemLab,DC=ad,DC=jemlab,DC=test')
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$log = "C:\JemLab\logs\join-$VMName-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
Start-Transcript -Path $log | Out-Null

$local = Get-Credential -UserName 'Administrator' -Message "$VMName LOCAL Administrator (set during Windows setup)"
$dom   = Get-LabCredential 'JemLab-DomainAdmin'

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
    try { $up = Invoke-Command -VMName $VMName -Credential $dom -ErrorAction Stop -ScriptBlock { $true } } catch { Start-Sleep -Seconds 15 }
}
if (-not $up) { throw 'Server did not come back in time; inspect the console.' }

Write-Host "`n== 3. Verify from the server (as domain admin) ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $dom -ScriptBlock {
    $cs = Get-CimInstance Win32_ComputerSystem
    "Name: $($cs.Name)  Domain: $($cs.Domain)  PartOfDomain: $($cs.PartOfDomain)"
    Get-NetIPConfiguration | Select-Object InterfaceAlias, @{n='IPv4';e={$_.IPv4Address.IPAddress}}, @{n='DNS';e={$_.DNSServer.ServerAddresses -join ','}} | Format-Table | Out-String
    "Secure channel: " + (Test-ComputerSecureChannel)
    nltest /dsgetdc:ad.jemlab.test 2>&1 | Select-Object -First 4 | Out-String
    gpupdate /force 2>&1 | Out-String
    gpresult /r /scope computer 2>&1 | Select-String -Pattern 'Applied Group Policy Objects' -Context 0, 5 | Out-String
}
Invoke-Command -VMName DC01 -Credential $dom -ArgumentList $VMName -ScriptBlock {
    param($n) Get-ADComputer $n -Properties OperatingSystem, DNSHostName | Select-Object Name, DNSHostName, OperatingSystem, DistinguishedName | Format-List | Out-String
}
Write-Host "`nDone. Log: $log" -ForegroundColor Green
Stop-Transcript | Out-Null
