# Patches one VM through a temporary internet connection. Update passes repeat, with a guest restart between them,
# because a cumulative update often appears only after the first restart.
# Order: checks, checkpoint (not on domain controllers), temporary adapter, up to -MaxPasses passes, adapter
# removal, verification.
# Domain controllers are refused unless -AllowDC is given. Patch one at a time.
# Updates run in a temporary SYSTEM scheduled task. If a pass times out the task is deleted, but an installation
# already running in the guest is not stopped.
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabPatchCycle.ps1 -VMName WIN11-01
# Needs the vault credential and C:\JemLab\logs. Log: C:\JemLab\logs\patch-<vm>-*.log
param([Parameter(Mandatory)][ValidateSet('WIN11-01', 'FS01', 'DC01', 'DC02')][string]$VMName, [int]$MaxPasses = 3, [int]$MaxInstallMinutes = 60, [switch]$AllowDC)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -VMName $VMName -MaxPasses $MaxPasses -MaxInstallMinutes $MaxInstallMinutes @(if ($AllowDC) { '-AllowDC' }); return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$log = "C:\JemLab\logs\patch-$VMName-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
$Nic = 'TempInternet'
$cred = Get-LabCredential 'JemLab-DomainAdmin'
$added = $false
$totalInstalled = 0; $lastRemaining = $null

function Get-State {
    Invoke-Command -VMName $VMName -Credential $cred -ScriptBlock {
        $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        [pscustomobject]@{ Os = "$($v.ProductName) build $($v.CurrentBuild).$($v.UBR)"
            Pending = [bool]((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'))
            Free = [math]::Round((Get-PSDrive C).Free / 1GB, 1) } }
}
function Wait-Guest([int]$Minutes = 20) {
    $deadline = (Get-Date).AddMinutes($Minutes); $up = $false
    while ((Get-Date) -lt $deadline -and -not $up) { try { $up = Invoke-Command -VMName $VMName -Credential $cred -ErrorAction Stop -ScriptBlock { $true } } catch { Start-Sleep 20 } }
    $up
}
function Invoke-Pass([int]$n) {
    Invoke-Command -VMName $VMName -Credential $cred -ArgumentList $MaxInstallMinutes -ScriptBlock {
        param($max)
        $script = @'
$out = 'C:\Windows\Temp\jemlab-wua.json'
$r = [ordered]@{ State = 'running'; Found = @(); Installed = @(); Failed = @(); NotStarted = @(); Reboot = $false; Error = $null }
try {
    $s = New-Object -ComObject Microsoft.Update.Session; $s.ClientApplicationID = 'JemLab'
    $found = $s.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Software' and IsHidden=0")
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $found.Updates) { if ($u.InstallationBehavior.CanRequestUserInput) { continue }; if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$coll.Add($u); $r.Found += $u.Title }
    if ($coll.Count -gt 0) {
        $d = $s.CreateUpdateDownloader(); $d.Updates = $coll; [void]$d.Download()
        $i = $s.CreateUpdateInstaller(); $i.Updates = $coll; $res = $i.Install()
        for ($k = 0; $k -lt $coll.Count; $k++) {
            $rc = $res.GetUpdateResult($k).ResultCode   # 0 not started, 2 succeeded, 3 succeeded with errors, 4 failed, 5 aborted
            $t = $coll.Item($k).Title
            if ($rc -in 2, 3) { $r.Installed += $t } elseif ($rc -eq 0) { $r.NotStarted += $t } else { $r.Failed += "$t (code $rc)" }
        }
        $r.Reboot = [bool]$res.RebootRequired
    }
    $r.State = 'done'
} catch { $r.State = 'error'; $r.Error = $_.Exception.Message }
$r | ConvertTo-Json -Depth 4 | Set-Content $out -Encoding UTF8
'@
        Set-Content 'C:\Windows\Temp\jemlab-wua.ps1' $script -Encoding UTF8
        Remove-Item 'C:\Windows\Temp\jemlab-wua.json' -ErrorAction SilentlyContinue
        try {
            schtasks /create /tn JemLabWUA /tr 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Temp\jemlab-wua.ps1' /sc once /st 00:00 /ru SYSTEM /rl HIGHEST /f 2>$null | Out-Null
            schtasks /run /tn JemLabWUA | Out-Null
            $deadline = (Get-Date).AddMinutes($max)
            while ((Get-Date) -lt $deadline -and -not (Test-Path 'C:\Windows\Temp\jemlab-wua.json')) { Start-Sleep -Seconds 20 }
            if (Test-Path 'C:\Windows\Temp\jemlab-wua.json') { Get-Content 'C:\Windows\Temp\jemlab-wua.json' -Raw } else { '{"State":"timeout"}' }
        } finally {
            schtasks /delete /tn JemLabWUA /f 2>$null | Out-Null
            Remove-Item 'C:\Windows\Temp\jemlab-wua.ps1' -ErrorAction SilentlyContinue
        } } | ConvertFrom-Json
}

try {
    if ($VMName -like 'DC0*' -and -not $AllowDC) { throw "$VMName is a domain controller; refusing without -AllowDC." }
    Log "Patch cycle for $VMName at $(Get-Date -Format s), up to $MaxPasses passes"
    if ((Get-VM $VMName).State -ne 'Running') { throw "$VMName is not running." }
    if (-not (Test-NetConnection go.microsoft.com -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue)) { throw 'Host has no internet.' }
    $pre = Get-State
    Log "Before: $($pre.Os); pending reboot: $($pre.Pending); free C: $($pre.Free) GB"
    if ($pre.Pending) { throw 'Pending reboot before patching; restart first.' }
    if ($pre.Free -lt 10) { throw 'Less than 10 GB free on C:.' }
    $availGB = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 1)
    Log "Host RAM available: $availGB GB"
    if ($availGB -lt 2.5) { throw "Host has only $availGB GB RAM available; close heavy applications first (need 2.5 GB)." }
    if ($VMName -like 'DC0*') { Log 'Domain controller: no checkpoint taken (restoring one DC checkpoint next to its partner causes USN rollback).' }
    else { $cp = "pre-patch $(Get-Date -Format 'yyyyMMdd-HHmm')"; Checkpoint-VM -Name $VMName -SnapshotName $cp; Log "Checkpoint created: $cp" }

    Add-VMNetworkAdapter -VMName $VMName -Name $Nic -SwitchName 'Default Switch'; $added = $true
    $mac = ((Get-VMNetworkAdapter -VMName $VMName -Name $Nic).MacAddress) -replace '[-:]', ''
    Log "Temporary NIC added (MAC $mac)."
    Start-Sleep -Seconds 20
    $net = Invoke-Command -VMName $VMName -Credential $cred -ArgumentList $mac -ScriptBlock {
        param($mac)
        $nic = Get-NetAdapter | Where-Object { ($_.MacAddress -replace '[-:]', '') -eq $mac }
        if (-not $nic) { return 'ABORT: NIC not found' }
        Set-DnsClient -InterfaceIndex $nic.ifIndex -RegisterThisConnectionsAddress $false
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -InterfaceMetric 5000
        $ip = $null; for ($i = 0; $i -lt 12 -and -not $ip; $i++) { $ip = (Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object IPAddress -notlike '169.254*').IPAddress; if (-not $ip) { Start-Sleep 5 } }
        if (-not $ip) { return 'ABORT: no DHCP lease' }
        if (-not (Test-NetConnection update.microsoft.com -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue)) { return 'ABORT: Windows Update unreachable' }
        "online via $ip" }
    Log "Network: $net"
    if ($net -like 'ABORT*') { throw $net }

    for ($pass = 1; $pass -le $MaxPasses; $pass++) {
        Log "`n-- Pass $pass of up to $MaxPasses ($(Get-Date -Format s))"
        $r = Invoke-Pass $pass
        Log "  Update run state: $($r.State)$(if ($r.Error) { ' error: ' + $r.Error })"
        Log "  Found: $(@($r.Found).Count)"; @($r.Found) | ForEach-Object { Log "    - $_" }
        Log "  Installed: $(@($r.Installed).Count); failed: $(@($r.Failed).Count); not started (retry next pass): $(@($r.NotStarted).Count); reboot required: $($r.Reboot)"
        @($r.Failed) | ForEach-Object { Log "    FAILED: $_" }
        if ($r.State -ne 'done') { Log "  Stopping: update run ended in state '$($r.State)'."; break }
        $totalInstalled += @($r.Installed).Count; $lastRemaining = @($r.NotStarted).Count + @($r.Failed).Count
        if (@($r.Found).Count -eq 0) { Log '  Nothing left to install.'; $lastRemaining = 0; break }
        $st = Get-State
        if ($st.Pending -or $r.Reboot -or @($r.NotStarted).Count -gt 0) {
            if ($pass -ge $MaxPasses) { Log "  Reached the maximum of $MaxPasses passes; restarting once more to finish pending updates."; }
            Log '  Restarting the guest before the next pass...'
            Restart-VM $VMName -Force; Start-Sleep -Seconds 60
            $ok = Wait-Guest 20; Log "  Back online: $ok"
            if (-not $ok) { throw 'Guest did not return after the restart.' }
            Start-Sleep -Seconds 45     # give network and update services time before the next scan
        } elseif ($pass -ge 1) { Log '  No restart needed; scanning again to confirm.' }
    }

    # Update-MpSignature is used because Windows Update can report a definition update as installed while an old
    # antimalware platform never loads it.
    Log "`n-- Microsoft Defender definitions ($(Get-Date -Format s))"
    $def = Invoke-Command -VMName $VMName -Credential $cred -ScriptBlock {
        $b = Get-MpComputerStatus
        $before = "version $($b.AntivirusSignatureVersion), age $($b.AntivirusSignatureAge) d, platform $($b.AMProductVersion)"
        try { Update-MpSignature -ErrorAction Stop; $a = Get-MpComputerStatus; "before: $before | after: version $($a.AntivirusSignatureVersion), age $($a.AntivirusSignatureAge) d, platform $($a.AMProductVersion)" }
        catch { "before: $before | UPDATE FAILED: $($_.Exception.Message -replace '\s+', ' ')" } }
    Log "  $def"
}
catch { Log "ERROR: $($_.Exception.Message)" }
finally {
    if ($added) {
        Log "`n--- Removing the temporary connection"
        try { Remove-VMNetworkAdapter -VMName $VMName -Name $Nic -ErrorAction Stop; Log 'Temporary NIC removed.' } catch { Log "ROLLBACK PROBLEM: $($_.Exception.Message). Remove '$Nic' manually." }
        Start-Sleep -Seconds 10
    }
    try {
        $st = Get-State
        Log "Reboot pending: $($st.Pending)"
        if ($st.Pending) { Log 'Restarting to complete the updates...'; Restart-VM $VMName -Force; Start-Sleep -Seconds 60; Log "Back online: $(Wait-Guest 20)" }
        $post = Invoke-Command -VMName $VMName -Credential $cred -ScriptBlock { [pscustomobject]@{ Os = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | ForEach-Object { "$($_.ProductName) build $($_.CurrentBuild).$($_.UBR)" }); Sc = $(if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) { Test-ComputerSecureChannel } else { $null }); Ips = ((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254*' }).IPAddress -join ', ') } }
        Log "After: $($post.Os); secure channel: $($post.Sc); IPv4: $($post.Ips); updates installed in total: $totalInstalled; unresolved at last pass: $lastRemaining"
        $dns = Invoke-Command -VMName DC01 -Credential $cred -ArgumentList $VMName -ScriptBlock { param($n) $r = Get-DnsServerResourceRecord -ZoneName ad.jemlab.test -Name $n -RRType A -ErrorAction SilentlyContinue; "AD DNS A records for ${n}: " + (($r | ForEach-Object { $_.RecordData.IPv4Address.IPAddressToString }) -join ', ') }
        Log $dns
    } catch { Log "Post-patch verification failed: $($_.Exception.Message)" }
    Log "`nLog saved: $log"
}
