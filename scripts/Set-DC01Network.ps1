# Sets DC01's static IP and DNS, allows ICMP echo from the lab subnet and renames it (restarts). Run before AD DS.
# Prompts for the guest Administrator credential.
$cred = Get-Credential -Message 'DC01 guest local Administrator'

Invoke-Command -VMName DC01 -Credential $cred -ScriptBlock {
    "Hostname: $env:COMPUTERNAME"
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up'
    if (@($nic).Count -ne 1) { throw "Expected exactly one Up adapter, found $(@($nic).Count)" }
    $nic | Format-Table Name, InterfaceDescription, Status, MacAddress

    Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress 192.168.77.10 -PrefixLength 24 | Out-Null
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses 192.168.77.10

    if (-not (Get-NetFirewallRule -DisplayName 'JemLab ICMPv4 Echo In' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName 'JemLab ICMPv4 Echo In' -Direction Inbound -Protocol ICMPv4 `
            -IcmpType 8 -RemoteAddress 192.168.77.0/24 -Action Allow | Out-Null
    }

    Get-NetIPConfiguration -InterfaceIndex $nic.ifIndex
    if ($env:COMPUTERNAME -ne 'DC01') { Rename-Computer -NewName DC01 -Restart -Force }
}
