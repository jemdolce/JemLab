# Gives one VM temporary internet access through a second network adapter on the Hyper-V Default Switch (NAT),
# runs connectivity checks, then removes the adapter in a finally block. If removal fails, the log says so and
# the adapter has to be removed by hand.
# The endpoint checks only show what is reachable. They do not restrict outbound traffic: while the adapter is
# attached, the VM's access is not filtered by this script.
# Domain controllers are refused unless -AllowDC is given.
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabEgressWindow.ps1 -VMName FS01                        # connectivity test only
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabEgressWindow.ps1 -VMName WIN11-01 -HoldMinutes 15    # stay connected for maintenance
# Needs the vault credential and C:\JemLab\logs. Log: C:\JemLab\logs\egress-<vm>-*.log
param([Parameter(Mandatory)][ValidateSet('WIN11-01', 'FS01', 'DC01', 'DC02')][string]$VMName, [int]$HoldMinutes = 0, [switch]$AllowDC)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -VMName $VMName -HoldMinutes $HoldMinutes @(if ($AllowDC) { '-AllowDC' }); return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$log = "C:\JemLab\logs\egress-$VMName-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$Nic = 'TempInternet'
$cred = Get-LabCredential 'JemLab-DomainAdmin'
$added = $false
try {
    if ($VMName -like 'DC0*' -and -not $AllowDC) { throw "$VMName is a domain controller (Tier 0); refusing. Use -AllowDC only for planned maintenance." }
    if ($HoldMinutes -gt 60) { throw 'HoldMinutes is capped at 60.' }
    Log "Temporary internet access for $VMName at $(Get-Date -Format s), hold $HoldMinutes min"
    if ((Get-VM $VMName).State -ne 'Running') { throw "$VMName is not running." }
    if (-not (Get-VMSwitch 'Default Switch' -ErrorAction SilentlyContinue)) { throw 'Default Switch not found.' }
    if (Get-VMNetworkAdapter -VMName $VMName -Name $Nic -ErrorAction SilentlyContinue) { throw "A '$Nic' adapter already exists on $VMName." }
    if (-not (Test-NetConnection go.microsoft.com -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue)) { throw 'Host has no internet.' }

    Add-VMNetworkAdapter -VMName $VMName -Name $Nic -SwitchName 'Default Switch'; $added = $true
    $mac = ((Get-VMNetworkAdapter -VMName $VMName -Name $Nic).MacAddress) -replace '[-:]', ''
    Log "Temporary NIC added (MAC $mac)."
    Start-Sleep -Seconds 20
    $res = Invoke-Command -VMName $VMName -Credential $cred -ArgumentList $mac, $HoldMinutes -ScriptBlock {
        param($mac, $hold)
        $o = @()
        $nic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '') -eq $mac }
        if (-not $nic) { return @('ABORT: temporary NIC not found in guest.') }
        Set-DnsClient -InterfaceIndex $nic.ifIndex -RegisterThisConnectionsAddress $false
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -InterfaceMetric 5000
        $ip = $null
        for ($i = 0; $i -lt 12 -and -not $ip; $i++) { $ip = (Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object IPAddress -notlike '169.254*').IPAddress; if (-not $ip) { Start-Sleep -Seconds 5 } }
        if (-not $ip) { return @('ABORT: no DHCP lease on the temporary NIC.') }
        $o += "Temp NIC IPv4 $ip, DNS " + ((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).ServerAddresses -join ',')
        $o += "Default route metrics: " + ((Get-NetRoute -DestinationPrefix 0.0.0.0/0 | ForEach-Object { "if$($_.InterfaceIndex)=$($_.RouteMetric + (Get-NetIPInterface -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4).InterfaceMetric)" }) -join ', ')
        # Connectivity checks for endpoints used by patching, activation, certificate revocation, Entra/Intune and time
        $targets = 'update.microsoft.com', 'download.windowsupdate.com', 'activation.sls.microsoft.com', 'ocsp.digicert.com', 'login.microsoftonline.com', 'enterpriseregistration.windows.net', 'time.windows.com'
        foreach ($t in $targets) {
            $dns = [bool](Resolve-DnsName $t -ErrorAction SilentlyContinue -QuickTimeout)
            $tcp = if ($t -eq 'time.windows.com') { 'n/a (UDP 123)' } else { Test-NetConnection $t -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue }
            $o += "{0,-38} DNS={1} TCP443={2}" -f $t, $dns, $tcp
        }
        $o += 'Lab reachability while online: DC01 389=' + (Test-NetConnection 192.168.77.10 -Port 389 -InformationLevel Quiet -WarningAction SilentlyContinue) + ', DC02 389=' + (Test-NetConnection 192.168.77.11 -Port 389 -InformationLevel Quiet -WarningAction SilentlyContinue)
        if ($hold -gt 0) { $o += "Window held open for $hold minute(s) for maintenance..."; Start-Sleep -Seconds ($hold * 60) }
        $o
    }
    $res | ForEach-Object { Log $_ }
}
catch { Log "ERROR: $($_.Exception.Message)" }
finally {
    if ($added) {
        Log "`n--- Cleanup"
        try { Remove-VMNetworkAdapter -VMName $VMName -Name $Nic -ErrorAction Stop; Log 'Temporary NIC removed.' } catch { Log "ROLLBACK PROBLEM: $($_.Exception.Message). Remove the '$Nic' adapter manually." }
        Start-Sleep -Seconds 10
        try {
            Log (Invoke-Command -VMName $VMName -Credential $cred -ErrorAction Stop -ScriptBlock {
                    'Remaining IPv4: ' + ((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254*' }).IPAddress -join ', ') + '   Pending reboot: ' + (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') })
            Log (Invoke-Command -VMName DC01 -Credential $cred -ArgumentList $VMName -ScriptBlock { param($n) $r = Get-DnsServerResourceRecord -ZoneName ad.jemlab.test -Name $n -RRType A -ErrorAction SilentlyContinue; "AD DNS A records for ${n}: " + (($r | ForEach-Object { $_.RecordData.IPv4Address.IPAddressToString }) -join ', ') + '   stray 172.x: ' + @($r | Where-Object { $_.RecordData.IPv4Address.IPAddressToString -like '172.*' }).Count })
        } catch { Log "Post-cleanup check failed: $($_.Exception.Message)" }
    }
    Log "`nLog saved: $log"
}
