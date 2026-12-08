# Failover test: shuts down DC01, then checks that WIN11-01 and FS01 can still resolve DNS, find a domain controller,
# authenticate users and reach shares through DC02. A test change (tuser01's description) is made on DC02 during the
# outage. DC01 is started again in the finally block; if it comes back, replication is checked and the change reverted.
# It also sets WIN11-01 and FS01 to use DC01 then DC02 for DNS, and leaves them that way.
# Limitation: net use receives the password as a command-line argument, so it can be seen by process listing or
# command-line auditing on WIN11-01 while it runs. Use it with lab test accounts only.
# Needs the vault credentials for the domain admin, jrivera and thr01, the test account tuser01, and C:\JemLab\logs.
#   pwsh -NoProfile -File C:\JemLab\scripts\Test-DCFailover.ps1
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$log = "C:\JemLab\logs\failover-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$adm = Get-LabCredential 'JemLab-DomainAdmin'
$dc01Stopped = $false
$marker = "failover test $(Get-Date -Format 'HHmmss')"
$origDesc = $null
try {
    Log "Failover test $(Get-Date -Format s)"
    # 0. Pre-checks; add DC02 as second DNS server on the clients
    Log "`n== 0. Pre-checks and client DNS"
    $pre = Invoke-Command -VMName DC01 -Credential $adm -ScriptBlock { (repadmin /replsummary | Select-String 'DC0\d' | Out-String).Trim() }
    Log $pre
    foreach ($vm in 'WIN11-01', 'FS01') {
        Invoke-Command -VMName $vm -Credential $adm -ScriptBlock {
            $nic = Get-NetAdapter | Where-Object Status -eq 'Up'
            Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses '192.168.77.10', '192.168.77.11'
            Clear-DnsClientCache
            "$env:COMPUTERNAME DNS now: " + ((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).ServerAddresses -join ', ')
        } | ForEach-Object { Log $_ }
    }
    $origDesc = Invoke-Command -VMName DC02 -Credential $adm -ScriptBlock { (Get-ADUser tuser01 -Properties Description).Description }

    # 1. Shut down DC01
    Log "`n== 1. Graceful shutdown of DC01"
    Stop-VM DC01
    $dc01Stopped = $true
    Log "DC01 state: $((Get-VM DC01).State)"
    Start-Sleep -Seconds 20

    # 2. Change something on DC02
    Invoke-Command -VMName DC02 -Credential $adm -ArgumentList $marker -ScriptBlock { param($m) Set-ADUser tuser01 -Description $m }
    Log "Change made on DC02 during the outage: tuser01 Description = '$marker'"

    # 3. Client checks with DC01 down
    $jr = Get-LabCredential 'JemLab-User-jrivera'; $hr = Get-LabCredential 'JemLab-User-thr01'
    foreach ($vm in 'WIN11-01', 'FS01') {
        Log "`n== 3. $vm with DC01 down"
        $r = Invoke-Command -VMName $vm -Credential $adm -ArgumentList $jr, $hr -ScriptBlock {
            param($jr, $hr)
            $o = @()
            Clear-DnsClientCache
            $o += 'DNS ad.jemlab.test -> ' + ((Resolve-DnsName ad.jemlab.test -Type A -ErrorAction SilentlyContinue | ForEach-Object IPAddress) -join ', ')
            $o += 'DNS SRV targets: ' + ((Resolve-DnsName _ldap._tcp.dc._msdcs.ad.jemlab.test -Type SRV -ErrorAction SilentlyContinue | Where-Object Type -eq SRV | ForEach-Object NameTarget) -join ', ')
            nltest /sc_reset:ad.jemlab.test 2>&1 | Out-Null
            $o += 'nltest dsgetdc: ' + ((nltest /dsgetdc:ad.jemlab.test 2>&1 | Select-String '\bDC:') -join '').Trim()
            $o += 'Secure channel: ' + (Test-ComputerSecureChannel)
            Add-Type -Namespace Lab -Name N -MemberDefinition @'
[DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
public static extern bool LogonUser(string u, string d, string p, int t, int pr, out System.IntPtr tok);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);
'@
            foreach ($c in $jr, $hr) {
                $n = $c.GetNetworkCredential()
                foreach ($t in 2, 3) {
                    $h = [IntPtr]::Zero
                    $ok = [Lab.N]::LogonUser($n.UserName, $n.Domain, $n.Password, $t, 0, [ref]$h)
                    $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
                    if ($ok) { [void][Lab.N]::CloseHandle($h) }
                    $o += "LogonUser $($n.UserName) type $t : " + $(if ($ok) { 'SUCCESS' } else { "FAILED ($err)" })
                }
            }
            $o
        }
        $r | ForEach-Object { Log $_ }
    }
    Log "`n== 4. Share access from WIN11-01 as jrivera (DC01 down)"
    $s = Invoke-Command -VMName WIN11-01 -Credential $adm -ArgumentList $jr -ScriptBlock {
        param($c) $n = $c.GetNetworkCredential()
        net use \\FS01.ad.jemlab.test\IPC$ /delete 2>&1 | Out-Null
        net use \\FS01.ad.jemlab.test\IPC$ /user:JEMLABAD\$($n.UserName) $n.Password 2>&1 | Out-Null
        $r = try { $null = Get-ChildItem \\FS01.ad.jemlab.test\IT -ErrorAction Stop; 'IT read OK' } catch { "IT read FAILED: $($_.Exception.Message)" }
        $d = try { Get-ChildItem \\FS01.ad.jemlab.test\HR -ErrorAction Stop | Out-Null; 'HR read OK (UNEXPECTED)' } catch { 'HR read denied (expected)' }
        net use \\FS01.ad.jemlab.test\IPC$ /delete 2>&1 | Out-Null
        "$r; $d"
    }
    Log $s
}
catch { Log "ERROR: $($_.Exception.Message)" }
finally {
    # 5. Start DC01 again
    if ($dc01Stopped) {
        Log "`n== 5. Starting DC01"
        Start-VM DC01
        $deadline = (Get-Date).AddMinutes(10); $up = $false
        while ((Get-Date) -lt $deadline -and -not $up) { Start-Sleep -Seconds 15; try { $up = Invoke-Command -VMName DC01 -Credential $adm -ErrorAction Stop -ScriptBlock { (Get-Service NTDS, Netlogon, DNS).Where({ $_.Status -ne 'Running' }).Count -eq 0 } } catch {} }
        Log "DC01 back with AD services running: $up"
        if ($up) {
            Start-Sleep -Seconds 90
            $v = Invoke-Command -VMName DC01 -Credential $adm -ArgumentList $marker -ScriptBlock {
                param($m)
                repadmin /syncall /AdeP 2>&1 | Out-Null
                Start-Sleep -Seconds 20
                $d = (Get-ADUser tuser01 -Properties Description).Description
                "Replicated to DC01: tuser01 Description = '$d' (expected '$m'): " + $(if ($d -eq $m) { 'PASS' } else { 'FAIL' })
                (repadmin /replsummary | Select-String 'DC0\d' | Out-String).Trim()
                'dcdiag /q: [' + ((dcdiag /q 2>&1 | Out-String).Trim() -replace '\s+', ' ') + ']'
            }
            $v | ForEach-Object { Log $_ }
            Invoke-Command -VMName DC02 -Credential $adm -ArgumentList $origDesc -ScriptBlock { param($o) if ($o) { Set-ADUser tuser01 -Description $o } else { Set-ADUser tuser01 -Clear Description } }
            Log "Test change reverted (original description: '$origDesc')."
        }
    }
    Log "`nLog saved: $log"
}
