# Temporarily connects a VM to the internet for evaluation license activation, then removes the connection.
# Run from an elevated PowerShell on the host:  pwsh -NoProfile -File C:\JemLab\scripts\Activate-EvalVM.ps1 -VMName WIN11-01
# Asks you to type ACTIVATE before changing anything. WIN11-01 and FS01 get a checkpoint first.
# Needs the vault credential. Log: C:\JemLab\logs\activate-<vm>-*.log
param([Parameter(Mandatory)][ValidateSet('WIN11-01', 'DC01', 'FS01', 'DC02')][string]$VMName)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -VMName $VMName; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
New-Item -ItemType Directory -Path C:\JemLab\logs -Force | Out-Null
$log = "C:\JemLab\logs\activate-$VMName-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$NicName = 'TempInternet'
$cred = Get-LabCredential 'JemLab-DomainAdmin'
$added = $false
try {
    Log "Activation run for $VMName at $(Get-Date -Format s) (host UTC $((Get-Date).ToUniversalTime().ToString('s')))"
    # Pre-checks
    $vm = Get-VM $VMName -ErrorAction Stop
    if ($vm.State -ne 'Running') { throw "$VMName is not running." }
    if (-not (Get-VMSwitch 'Default Switch' -ErrorAction SilentlyContinue)) { throw 'Default Switch not found.' }
    if (Get-VMNetworkAdapter -VMName $VMName -Name $NicName -ErrorAction SilentlyContinue) { throw "A '$NicName' adapter already exists on $VMName; remove it first (see rollback)." }
    if (-not (Test-NetConnection go.microsoft.com -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue)) { throw 'Host has no internet (go.microsoft.com:443 unreachable).' }
    $g = Invoke-Command -VMName $VMName -Credential $cred -ErrorAction Stop -ScriptBlock { [pscustomobject]@{ Utc = (Get-Date).ToUniversalTime(); Pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') } }
    $skew = [math]::Abs(((Get-Date).ToUniversalTime() - $g.Utc).TotalSeconds)
    Log "Pre-checks OK. Guest/host UTC skew: $([math]::Round($skew)) s. Pending reboot: $($g.Pending)"
    if ($skew -gt 120) { throw 'Clock skew over 2 minutes; fix time before activating.' }
    Log "`nThis will add a temporary NIC on 'Default Switch' (outbound NAT via the host's Wi-Fi) to $VMName, activate Windows, then remove it."
    if ((Read-Host 'Type ACTIVATE to continue') -cne 'ACTIVATE') { Log 'Cancelled by user. Nothing changed.'; return }

    # Checkpoint
    if ($VMName -in 'WIN11-01', 'FS01') {
        $cp = "pre-activation $(Get-Date -Format 'yyyyMMdd-HHmm')"
        Checkpoint-VM -Name $VMName -SnapshotName $cp
        Log "Checkpoint created: $cp"
    } else { Log "${VMName}: no checkpoint taken (restoring a DC checkpoint is risky for AD, and with two DCs causes USN rollback)." }

    Add-VMNetworkAdapter -VMName $VMName -Name $NicName -SwitchName 'Default Switch'
    $added = $true
    $mac = ((Get-VMNetworkAdapter -VMName $VMName -Name $NicName).MacAddress) -replace '[-:]', ''
    Log "Temporary NIC added (MAC $mac)."
    Start-Sleep -Seconds 20

    # Keep the temporary adapter out of AD DNS and below the lab adapter, then activate
    $result = Invoke-Command -VMName $VMName -Credential $cred -ArgumentList $mac -ErrorAction Stop -ScriptBlock {
        param($mac)
        $out = @()
        $nic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '') -eq $mac }
        if (-not $nic) { return @('ABORT: temporary NIC not found in guest.') }
        Set-DnsClient -InterfaceIndex $nic.ifIndex -RegisterThisConnectionsAddress $false
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -InterfaceMetric 5000
        $ip = $null
        for ($i = 0; $i -lt 12 -and -not $ip; $i++) {
            $ip = (Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '169.254*' }).IPAddress
            if (-not $ip) { Start-Sleep -Seconds 5 }
        }
        if (-not $ip) { return @('ABORT: no DHCP lease on the temporary NIC.') }
        $out += "Temp NIC $($nic.Name) IPv4 $ip, DNS: " + ((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).ServerAddresses -join ',')
        $targets = 'go.microsoft.com', 'activation.sls.microsoft.com'
        $reach = foreach ($t in $targets) { "{0}: DNS={1} TCP443={2}" -f $t, [bool](Resolve-DnsName $t -ErrorAction SilentlyContinue -QuickTimeout), (Test-NetConnection $t -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue) }
        $out += $reach
        if (-not ($reach -match 'TCP443=True')) { return $out + 'ABORT: activation endpoints unreachable; not activating.' }
        $out += 'slmgr /ato: ' + ((cscript //nologo C:\Windows\System32\slmgr.vbs /ato 2>&1) -join ' ')
        Start-Sleep -Seconds 10
        $p = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | Where-Object { $_.Name -like 'Windows*' }
        foreach ($x in $p) {
            $s = @{0='Unlicensed';1='Licensed';2='OOB grace';3='OOT grace';4='Non-genuine grace';5='Notification';6='Extended grace'}[[int]$x.LicenseStatus]
            $out += "After activation: $s, GracePeriodRemaining(min)=$($x.GracePeriodRemaining), EvaluationEndDate=$($x.EvaluationEndDate)"
        }
        $out += 'slmgr /xpr: ' + ((cscript //nologo C:\Windows\System32\slmgr.vbs /xpr 2>&1) -join ' ')
        $out
    }
    $result | ForEach-Object { Log $_ }
}
catch { Log "ERROR: $($_.Exception.Message)" }
finally {
    if ($added) {
        Log "`n--- Rollback"
        try { Remove-VMNetworkAdapter -VMName $VMName -Name $NicName -ErrorAction Stop; Log 'Temporary NIC removed.' } catch { Log "ROLLBACK PROBLEM: $($_.Exception.Message). Remove the '$NicName' adapter manually." }
        Start-Sleep -Seconds 10
        try {
            $chk = Invoke-Command -VMName $VMName -Credential $cred -ErrorAction Stop -ScriptBlock {
                $ips = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254*' } | ForEach-Object IPAddress
                "Remaining IPv4 addresses: $($ips -join ', ')   Pending reboot: " + (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
            }
            Log $chk
        } catch { Log "Post-rollback guest check failed: $($_.Exception.Message)" }
        # The Default Switch hands out 172.x addresses; none should appear in AD DNS
        try {
            $short = $VMName
            $dns = Invoke-Command -VMName DC01 -Credential $cred -ArgumentList $short -ErrorAction Stop -ScriptBlock {
                param($n)
                $r = Get-DnsServerResourceRecord -ZoneName ad.jemlab.test -Name $n -RRType A -ErrorAction SilentlyContinue
                $stray = @($r | Where-Object { $_.RecordData.IPv4Address.IPAddressToString -like '172.*' })
                "A records for ${n}: " + (($r | ForEach-Object { $_.RecordData.IPv4Address.IPAddressToString }) -join ', ') + "   stray 172.x records: $($stray.Count)"
            }
            Log $dns
            if ($dns -notmatch 'stray 172\.x records: 0') { Log 'ACTION NEEDED: stray 172.x DNS record(s) exist; they must be removed deliberately before continuing.' }
        } catch { Log "DNS record check failed: $($_.Exception.Message)" }
        if ($VMName -in 'DC01', 'DC02') {
            try { Log (Invoke-Command -VMName $VMName -Credential $cred -ErrorAction Stop -ScriptBlock { (nltest /dsgetdc:ad.jemlab.test 2>&1 | Select-Object -First 3) -join ' | ' }) } catch { Log "nltest failed: $($_.Exception.Message)" }
        }
    }
    Log "`nLog saved: $log"
}
