# Command Center collectors. Each writes one timestamped JSON file to commandcenter\data with a status of
# ok, partial (some sources failed) or unavailable (nothing could be read). They only read from the lab.
# They use the vault's Domain Admin credential on the host; no narrower collection account is set up.
# Jeff Hicks' Hyper-V health report was a reference for collecting and presenting health data. See REFERENCES.md.
#   pwsh -NoProfile -File C:\JemLab\commandcenter\Update-CCData.ps1 [-Collector infra|guests|ad|security|ops|all]
param([ValidateSet('infra', 'guests', 'ad', 'security', 'ops', 'all')][string]$Collector = 'all')
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -Collector $Collector; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
Enter-LabLock -TimeoutMinutes 20          # released when this process exits
$Root = 'C:\JemLab\commandcenter'; $DataDir = "$Root\data"
New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
$script:Cred = $null
function Cred { if (-not $script:Cred) { $script:Cred = Get-LabCredential 'JemLab-DomainAdmin' }; $script:Cred }

function Save-CC([string]$Name, [string]$Status, $Errors, $Data, [int]$Ms) {
    $o = [ordered]@{ collector = $Name; collectedUtc = (Get-Date).ToUniversalTime().ToString('o'); durationMs = $Ms; status = $Status; errors = @($Errors); data = $Data }
    $tmp = "$DataDir\$Name.json.tmp"
    $o | ConvertTo-Json -Depth 8 -Compress | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination "$DataDir\$Name.json" -Force
}
function Tcp([string]$ip, [int]$port) {
    try { $c = New-Object Net.Sockets.TcpClient; $t = $c.ConnectAsync($ip, $port); $ok = $t.Wait(1500) -and $c.Connected; $c.Dispose(); $ok } catch { $false }
}
function Run([string]$Name, [scriptblock]$Body) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $errs = [System.Collections.Generic.List[string]]::new()
    try { $r = & $Body $errs; $st = $(if ($r.ok -eq $false) { 'unavailable' } elseif ($errs.Count) { 'partial' } else { 'ok' }); Save-CC $Name $st $errs $r.data ([int]$sw.ElapsedMilliseconds) }
    catch { Save-CC $Name 'unavailable' @($_.Exception.Message) $null ([int]$sw.ElapsedMilliseconds) }
}
$Vms = @{ 'DC01' = '192.168.77.10'; 'DC02' = '192.168.77.11'; 'FS01' = '192.168.77.20'; 'WIN11-01' = '192.168.77.50' }

# Infrastructure (host side, no guest credentials)
function Collect-Infra {
    Run 'infra' { param($errs)
        $os = Get-CimInstance Win32_OperatingSystem; $cpu = Get-CimInstance Win32_Processor; $d = Get-PSDrive C
        $host_ = [ordered]@{
            ramTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1); ramAvailableGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
            cpuLoadPct = [int]($cpu | Measure-Object LoadPercentage -Average).Average; cpuThreads = $cpu.NumberOfLogicalProcessors
            diskCFreeGB = [math]::Round($d.Free / 1GB, 0); diskCUsedGB = [math]::Round($d.Used / 1GB, 0)
            committedGB = [math]::Round((Get-Counter '\Memory\Committed Bytes').CounterSamples[0].CookedValue / 1GB, 1)
            uptimeHours = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) }
        $vms = foreach ($v in Get-VM) {
            $m = $null; try { $m = Measure-VM -VMName $v.Name -ErrorAction Stop } catch { }
            $disk = 0; foreach ($h in Get-VMHardDiskDrive -VMName $v.Name) { $p = $h.Path; while ($p) { $x = Get-VHD $p; $disk += $x.FileSize; $p = $x.ParentPath } }
            [ordered]@{ name = $v.Name; state = [string]$v.State; heartbeat = [string]$v.Heartbeat; uptimeHours = [math]::Round($v.Uptime.TotalHours, 1)
                cpuPct = $v.CPUUsage; vcpu = $v.ProcessorCount
                memAssignedGB = [math]::Round($v.MemoryAssigned / 1GB, 2); memDemandGB = [math]::Round($v.MemoryDemand / 1GB, 2)
                memStartupGB = [math]::Round($v.MemoryStartup / 1GB, 1); memMinGB = [math]::Round($v.MemoryMinimum / 1GB, 1); memMaxGB = [math]::Round($v.MemoryMaximum / 1GB, 1)
                meteredMaxMemMB = $(if ($m) { $m.MaximumMemoryUsage } else { $null })
                diskOnHostGB = [math]::Round($disk / 1GB, 1); checkpoints = @(Get-VMSnapshot -VMName $v.Name).Count
                nics = @(Get-VMNetworkAdapter -VMName $v.Name | ForEach-Object { "$($_.Name)@$($_.SwitchName)" }) } }
        $conn = [ordered]@{
            'DC01' = [ordered]@{ dns53 = Tcp '192.168.77.10' 53; kerberos88 = Tcp '192.168.77.10' 88; ldap389 = Tcp '192.168.77.10' 389; smb445 = Tcp '192.168.77.10' 445 }
            'DC02' = [ordered]@{ dns53 = Tcp '192.168.77.11' 53; kerberos88 = Tcp '192.168.77.11' 88; ldap389 = Tcp '192.168.77.11' 389; smb445 = Tcp '192.168.77.11' 445 }
            'FS01' = [ordered]@{ smb445 = Tcp '192.168.77.20' 445 } }
        @{ data = [ordered]@{ host = $host_; vms = @($vms); connectivity = $conn } } }
}

# Guests (PowerShell Direct)
function Collect-Guests {
    Run 'guests' { param($errs)
        $out = [ordered]@{}; $okCount = 0
        foreach ($name in $Vms.Keys) {
            try {
                $g = Invoke-Command -VMName $name -Credential (Cred) -ErrorAction Stop -ScriptBlock {
                    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
                    $svc = @(Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" | Where-Object { $_.Name -notmatch 'sppsvc|gupdate|RemoteRegistry|CDPSvc|MapsBroker|edgeupdate|TrustedInstaller|WbioSrvc|tiledatamodelsvc|BITS|clr_optimization|DoSvc|ShellHWDetection' } | ForEach-Object Name)
                    $lic = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | Where-Object Name -like 'Windows*' | Select-Object -First 1
                    $mp = $null; try { $mp = Get-MpComputerStatus } catch { }
                    $fw = @(Get-NetFirewallProfile | ForEach-Object { [bool]$_.Enabled })
                    [ordered]@{
                        os = "$((Get-CimInstance Win32_OperatingSystem).Caption -replace '^Microsoft ', '') $($cv.CurrentBuild).$($cv.UBR)"; bootUtc = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')
                        utc = (Get-Date).ToUniversalTime().ToString('o')
                        pendingReboot = [bool]((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'))
                        timeSource = (w32tm /query /source) -join ''; diskCFreeGB = [math]::Round((Get-PSDrive C).Free / 1GB, 0)
                        autoServicesNotRunning = $svc
                        licenseStatus = $lic.LicenseStatus; licenseDaysLeft = $(if ($lic.GracePeriodRemaining) { [math]::Round($lic.GracePeriodRemaining / 1440) } else { $null })
                        defenderRealtime = $(if ($mp) { [bool]$mp.RealTimeProtectionEnabled } else { $null }); defenderSignatureAgeDays = $(if ($mp) { $mp.AntivirusSignatureAge } else { $null })
                        firewallAllProfiles = [bool](@($fw | Where-Object { -not $_ }).Count -eq 0)
                        dnsServers = ((Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object ServerAddresses | ForEach-Object { $_.ServerAddresses }) -join ',')
                        secureChannel = $(if ((Get-CimInstance Win32_ComputerSystem).DomainRole -in 1, 3) { [bool](Test-ComputerSecureChannel) } else { $null })   # members only: a DC has no member-style secure channel
                        shares = $(if (Get-Command Get-SmbShare -ErrorAction SilentlyContinue) { @(Get-SmbShare | Where-Object { $_.Name -notmatch '\$$' -and $_.Name -notin 'SYSVOL', 'NETLOGON' }).Count } else { 0 })
                    } }
                $skew = [math]::Round(([datetime]::Parse($g.utc).ToUniversalTime() - (Get-Date).ToUniversalTime()).TotalSeconds, 1)
                $g['clockSkewSeconds'] = $skew; $g['reachable'] = $true; $out[$name] = $g; $okCount++
            } catch { $out[$name] = [ordered]@{ reachable = $false; reason = ($_.Exception.Message -replace '\s+', ' ') }; $errs.Add("${name}: guest unreachable ($($_.Exception.Message -replace '\s+', ' '))") }
        }
        @{ ok = ($okCount -gt 0); data = $out } }
}

# Active Directory, from whichever DC answers
function Collect-AD {
    Run 'ad' { param($errs)
        $dc = $null
        foreach ($c in 'DC01', 'DC02') { try { Invoke-Command -VMName $c -Credential (Cred) -ErrorAction Stop -ScriptBlock { $true } | Out-Null; $dc = $c; break } catch { $errs.Add("$c unreachable for AD collection") } }
        if (-not $dc) { return @{ ok = $false } }
        $d = Invoke-Command -VMName $dc -Credential (Cred) -ScriptBlock {
            Import-Module ActiveDirectory, GroupPolicy, DnsServer -ErrorAction SilentlyContinue
            $r = [ordered]@{}; $e = @()
            try {
                $dom = Get-ADDomain; $for = Get-ADForest
                $r.domain = [ordered]@{ name = $dom.DNSRoot; netbios = $dom.NetBIOSName; domainMode = [string]$dom.DomainMode; forestMode = [string]$for.ForestMode
                    pdc = $dom.PDCEmulator; ridMaster = $dom.RIDMaster; infraMaster = $dom.InfrastructureMaster; schemaMaster = $for.SchemaMaster; namingMaster = $for.DomainNamingMaster }
                $r.dcs = @(Get-ADDomainController -Filter * | ForEach-Object { [ordered]@{ name = $_.Name; ip = $_.IPv4Address; site = $_.Site; gc = $_.IsGlobalCatalog; os = $_.OperatingSystem } })
            } catch { $e += "domain/dcs: $($_.Exception.Message)" }
            try {
                $r.replication = @(Get-ADReplicationPartnerMetadata -Target * -Scope Server | ForEach-Object { [ordered]@{ server = $_.Server; partner = ($_.Partner -replace '^CN=NTDS Settings,CN=', '' -replace ',CN=Servers.*', ''); lastSuccessUtc = $(if ($_.LastReplicationSuccess) { $_.LastReplicationSuccess.ToUniversalTime().ToString('o') }); lastResult = $_.LastReplicationResult; consecutiveFailures = $_.ConsecutiveReplicationFailures } })
            } catch { $e += "replication: $($_.Exception.Message)" }
            try {
                $u = Get-ADUser -Filter * -Properties Enabled, LockedOut, LastLogonDate, PasswordLastSet, PasswordNeverExpires, 'msDS-UserPasswordExpiryTimeComputed', Department
                $now = Get-Date
                $exp = @($u | Where-Object { $_.Enabled -and -not $_.PasswordNeverExpires -and $_.PasswordLastSet } | ForEach-Object {
                        $t = $_.'msDS-UserPasswordExpiryTimeComputed'; if ($t -and $t -lt 9223372036854775807) { [pscustomobject]@{ sam = $_.SamAccountName; expires = [datetime]::FromFileTime($t) } } } | Sort-Object expires | Select-Object -First 8)
                $r.users = [ordered]@{ total = @($u).Count; enabled = @($u | Where-Object Enabled).Count; disabled = @($u | Where-Object { -not $_.Enabled }).Count
                    lockedOut = @($u | Where-Object LockedOut | ForEach-Object SamAccountName)
                    mustChangePassword = @($u | Where-Object { $_.Enabled -and -not $_.PasswordLastSet }).Count   # no PasswordLastSet: change required at next sign-in
                    passwordNeverExpires = @($u | Where-Object { $_.Enabled -and $_.PasswordNeverExpires } | ForEach-Object SamAccountName)
                    passwordExpiringSoonest = @($exp | ForEach-Object { [ordered]@{ sam = $_.sam; expiresUtc = $_.expires.ToUniversalTime().ToString('o'); daysLeft = [math]::Round(($_.expires - $now).TotalDays) } }) }
                $r.counts = [ordered]@{ groups = @(Get-ADGroup -Filter *).Count; computers = @(Get-ADComputer -Filter *).Count }
            } catch { $e += "users: $($_.Exception.Message)" }
            try {
                $r.groups = [ordered]@{}
                foreach ($g in 'Domain Admins', 'Enterprise Admins', 'Schema Admins', 'Protected Users', 'RG-Tier0-Admins', 'RG-ServerAdmins', 'RG-Helpdesk') {
                    # null means the group could not be read, which is different from an empty group
                    try { $r.groups[$g] = @(Get-ADGroupMember $g -Recursive -ErrorAction Stop | ForEach-Object SamAccountName | Sort-Object) }
                    catch { $r.groups[$g] = $null; $e += "group ${g}: $($_.Exception.Message)" }
                }
            } catch { $e += "groups: $($_.Exception.Message)" }
            try { $r.gpos = @(Get-GPO -All | Sort-Object DisplayName | ForEach-Object { [ordered]@{ name = $_.DisplayName; status = [string]$_.GpoStatus; modifiedUtc = $_.ModificationTime.ToUniversalTime().ToString('o'); computerVersion = $_.Computer.DSVersion; userVersion = $_.User.DSVersion } }) } catch { $e += "gpos: $($_.Exception.Message)" }
            try {
                $r.dns = [ordered]@{ srvTargets = @(Resolve-DnsName _ldap._tcp.dc._msdcs.ad.jemlab.test -Type SRV -ErrorAction Stop | Where-Object Type -eq SRV | ForEach-Object NameTarget)
                    zones = @(Get-DnsServerZone | Where-Object { -not $_.IsAutoCreated } | ForEach-Object ZoneName); forwarders = @((Get-DnsServerForwarder).IPAddress | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
            } catch { $e += "dns: $($_.Exception.Message)" }
            try { $r.pso = @(Get-ADFineGrainedPasswordPolicy -Filter * | ForEach-Object { [ordered]@{ name = $_.Name; minLength = $_.MinPasswordLength; lockoutThreshold = $_.LockoutThreshold; maxAgeDays = $_.MaxPasswordAge.Days } }) } catch { $e += "pso: $($_.Exception.Message)" }
            $r.errors = $e; $r }
        foreach ($x in $d.errors) { $errs.Add($x) }
        $d.Remove('errors'); $d['collectedFrom'] = $dc
        @{ data = $d } }
}

# Security events from both DCs, last 24 hours
function Collect-Security {
    Run 'security' { param($errs)
        $ev = @(); $okDcs = @()
        foreach ($dc in 'DC01', 'DC02') {
            try {
                $ev += Invoke-Command -VMName $dc -Credential (Cred) -ErrorAction Stop -ScriptBlock {
                    $since = (Get-Date).AddHours(-24)
                    Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4625, 4771, 4740, 4720, 4722, 4723, 4724, 4725, 4726, 4728, 4729, 4732, 4733, 4756, 4757, 4767, 1102; StartTime = $since } -ErrorAction SilentlyContinue | ForEach-Object {
                        $x = [xml]$_.ToXml(); $d = @{}; foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
                        [pscustomobject]@{ t = $_.TimeCreated.ToUniversalTime().ToString('o'); id = $_.Id; dc = $env:COMPUTERNAME; user = $d.TargetUserName; subject = $d.SubjectUserName; member = $d.MemberName; status = $(if ($d.Status) { $d.Status } else { $d.FailureCode }); ip = ($d.IpAddress -replace '^::ffff:', '') } } }
                $okDcs += $dc
            } catch { $errs.Add("${dc}: security log unreadable ($($_.Exception.Message -replace '\s+', ' '))") }
        }
        if (-not $okDcs) { return @{ ok = $false } }
        # Security logs are local to each DC and not replicated. Entries with the same second, ID, user and member are
        # counted once. This is approximate, and two failed sign-ins within one second are also merged.
        $ev = $ev | Where-Object { $_.user -notmatch 'PSDirectVMLegacy' } | Sort-Object t | Group-Object { "$($_.t.Substring(0, 19))|$($_.id)|$($_.user)|$($_.member)" } | ForEach-Object { $_.Group[0] }
        $priv = 'Domain Admins', 'Enterprise Admins', 'Schema Admins', 'Administrators', 'Protected Users', 'RG-Tier0-Admins', 'RG-ServerAdmins', 'RG-Helpdesk'
        $fails = @($ev | Where-Object { $_.id -in 4625, 4771 })
        $grp = @($ev | Where-Object { $_.id -in 4728, 4729, 4732, 4733, 4756, 4757 -and $_.subject -ne 'MINWINPC$' })   # MINWINPC$ = Windows setup noise at first boot
        $why = @{ '0x18' = 'wrong password'; '0xc000006a' = 'wrong password'; '0xc000006d' = 'bad logon'; '0x12' = 'locked/disabled'; '0xc0000234' = 'locked' }
        @{ data = [ordered]@{ windowHours = 24; dcsRead = $okDcs
                counts = [ordered]@{ failedAuth = $fails.Count; lockouts = @($ev | Where-Object id -eq 4740).Count; groupChanges = $grp.Count
                    privilegedGroupChanges = @($grp | Where-Object { $_.user -in $priv }).Count; accountsCreated = @($ev | Where-Object id -eq 4720).Count
                    passwordResets = @($ev | Where-Object id -eq 4724).Count; passwordChanges = @($ev | Where-Object id -eq 4723).Count; logCleared = @($ev | Where-Object id -eq 1102).Count }
                topFailedAccounts = @($fails | Group-Object user | Sort-Object Count -Descending | Select-Object -First 6 | ForEach-Object { [ordered]@{ account = $_.Name; count = $_.Count } })
                recentFailures = @($fails | Sort-Object t -Descending | Select-Object -First 12 | ForEach-Object { [ordered]@{ t = $_.t; user = $_.user; reason = $(if ($why[([string]$_.status).ToLower()]) { $why[([string]$_.status).ToLower()] } else { $_.status }); source = $_.ip } })
                recentGroupChanges = @($grp | Sort-Object t -Descending | Select-Object -First 12 | ForEach-Object { [ordered]@{ t = $_.t; group = $_.user; change = $(if ($_.id -in 4729, 4733, 4757) { 'removed' } else { 'added' }); member = (($_.member -split ',')[0] -replace '^CN='); by = $_.subject; privileged = ($_.user -in $priv) } })
                recentLockouts = @($ev | Where-Object id -eq 4740 | Sort-Object t -Descending | Select-Object -First 8 | ForEach-Object { [ordered]@{ t = $_.t; account = $_.user; sourceMachine = $_.subject } })
                vulnerabilityFindings = [ordered]@{ available = $false; reason = 'No vulnerability scanner deployed yet (planned: Wazuh vulnerability detection or Nessus Essentials).' } } } }
}

# Operations: logs, checkpoints, backups, drift
function Collect-Ops {
    Run 'ops' { param($errs)
        $logs = Get-ChildItem C:\JemLab\logs -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
        $patch = [ordered]@{}
        foreach ($vm in $Vms.Keys) {
            $f = $logs | Where-Object { $_.Name -like "patch-$vm-*" } | Where-Object { (Get-Content $_.FullName -Raw) -match 'Update run state' } | Select-Object -First 1
            if ($f) { $t = Get-Content $f.FullName; $inst = ($t | Select-String 'Installed: (\d+); failed: (\d+)').Matches | Select-Object -First 1
                $patch[$vm] = [ordered]@{ lastRunUtc = $f.LastWriteTime.ToUniversalTime().ToString('o'); before = (($t | Select-String '^Before: (.*?);').Matches | Select-Object -First 1).Groups[1].Value; after = (($t | Select-String '^After: (.*?);').Matches | Select-Object -First 1).Groups[1].Value
                    installed = $(if ($inst) { [int]$inst.Groups[1].Value }); failed = $(if ($inst) { [int]$inst.Groups[2].Value }); log = $f.Name }
            } else { $patch[$vm] = [ordered]@{ lastRunUtc = $null; note = 'never patched through the patch cycle' } }
        }
        $hl = $logs | Where-Object { $_.Name -like 'labhealth-*' } | Select-Object -First 1
        $health = if ($hl) { $t = Get-Content $hl.FullName -Raw; [ordered]@{ lastRunUtc = $hl.LastWriteTime.ToUniversalTime().ToString('o'); summary = (($t -split "`n" | Where-Object { $_ -match '^SUMMARY' }) -join '').Trim(); failed = (($t -split "`n" | Where-Object { $_ -match '^FAILED' }) -join '').Trim(); log = $hl.Name } } else { $null }
        # operational run logs only, and at most two health runs
        $opsLogs = @($logs | Where-Object { $_.Name -match '^(patch|patch-wave|labhealth|laps-(preflight|apply|test)|egress|activate|failover|drill-systemstate|drill-auth-restore|join|promote|build|checkpoint|hardening|protected-users|labmode|rearm|dc01-health)[-.]' -and $_.Extension -eq '.log' })
        $opsLogs = @((@($opsLogs | Where-Object Name -notlike 'labhealth-*' | Select-Object -First 12) + @($opsLogs | Where-Object Name -like 'labhealth-*' | Select-Object -First 2)) | Sort-Object LastWriteTime -Descending)
        $auto = @($opsLogs | Select-Object -First 14 | ForEach-Object { $c = Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue; [ordered]@{ name = $_.Name; whenUtc = $_.LastWriteTime.ToUniversalTime().ToString('o'); sizeKB = [math]::Round($_.Length / 1KB, 1); flagged = [bool]($c -match 'ERROR:|ABORT|ROLLBACK PROBLEM|FAIL') } })
        $cps = @(Get-VM | ForEach-Object { $v = $_.Name; Get-VMSnapshot -VMName $v | ForEach-Object { [ordered]@{ vm = $v; name = $_.Name; ageDays = [math]::Round(((Get-Date) - $_.CreationTime).TotalDays, 1) } } })
        # Only folders in the Hyper-V export layout count as VM backups; policy backups and rollback files do not.
        $bk = @(Get-ChildItem C:\JemLab\backups -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path "$($_.FullName)\*\Virtual Machines" } | ForEach-Object { [ordered]@{ name = $_.Name; ageDays = [math]::Round(((Get-Date) - $_.CreationTime).TotalDays, 1); sizeGB = [math]::Round((Get-ChildItem $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum / 1GB, 1)
                    note = $(if ($_.Name -eq 'DC01-2026-10-21') { 'Pre-dates DC02 (single-DC era). Do not import beside a live DC.' }) } })
        # System-state backups live inside a virtual disk attached to each DC; its last write time approximates the last backup
        foreach ($bd in @(Get-ChildItem C:\JemLab\backups -Filter '*-backup-target.vhdx' -File -ErrorAction SilentlyContinue)) {
            $bk += [ordered]@{ name = ($bd.Name -replace '-backup-target\.vhdx$', '') + ' system state (backup disk image)'; ageDays = [math]::Round(((Get-Date) - $bd.LastWriteTime).TotalDays, 1); sizeGB = [math]::Round($bd.Length / 1GB, 1); note = 'Same host disk as the VMs: no off-host copy yet. Contains AD secrets.' } }
        $bk = @($bk | Sort-Object { $_.ageDays })
        # drift: baseline versus live data from the other collectors
        $script:drift = [System.Collections.Generic.List[object]]::new()
        $base = Get-Content "$Root\config\baseline.json" -Raw | ConvertFrom-Json
        $ad = if (Test-Path "$DataDir\ad.json") { Get-Content "$DataDir\ad.json" -Raw | ConvertFrom-Json } else { $null }
        $gs = if (Test-Path "$DataDir\guests.json") { Get-Content "$DataDir\guests.json" -Raw | ConvertFrom-Json } else { $null }
        function D([string]$n, $exp, $act, [bool]$ok) { $script:drift.Add([ordered]@{ check = $n; expected = "$exp"; actual = "$act"; ok = $ok }) }
        if ($ad -and $ad.data.groups) {
            if ($null -ne $ad.data.groups.'Protected Users') { $a = @($ad.data.groups.'Protected Users') | Sort-Object; $e = @($base.protectedUsers) | Sort-Object; D 'Protected Users membership' ($e -join ', ') ($a -join ', ') (($a -join ',') -eq ($e -join ',')) }
            else { $errs.Add('drift: Protected Users could not be read') }
            # recursive membership, so this lists accounts (the tests check the direct members, which include RG-Tier0-Admins)
            if ($null -ne $ad.data.groups.'Domain Admins') { $a = @($ad.data.groups.'Domain Admins') | Sort-Object; $e = @($base.domainAdmins) | Sort-Object; D 'Domain Admins (recursive)' ($e -join ', ') ($a -join ', ') (($a -join ',') -eq ($e -join ',')) }
            else { $errs.Add('drift: Domain Admins could not be read') }
            D 'Domain controllers' $base.domainControllers @($ad.data.dcs).Count (@($ad.data.dcs).Count -eq $base.domainControllers)
            $pn = (@($ad.data.pso | ForEach-Object name) | Sort-Object) -join ','; D 'Password policies' (($base.psoNames | Sort-Object) -join ',') $pn ($pn -eq (($base.psoNames | Sort-Object) -join ','))
        } else { $errs.Add('drift: AD data not available yet') }
        if ($gs) {
            foreach ($m in 'WIN11-01', 'FS01') { $x = $gs.data.$m; if ($x.reachable) { D "$m DNS servers" $base.memberDnsServers $x.dnsServers ($x.dnsServers -eq $base.memberDnsServers) } }
            if ($gs.data.FS01.reachable) { D 'FS01 file shares' $base.fileShares $gs.data.FS01.shares ($gs.data.FS01.shares -eq $base.fileShares) }
            foreach ($n in 'DC01', 'DC02', 'FS01', 'WIN11-01') { $x = $gs.data.$n; if ($x.reachable) { D "$n Defender real-time" $base.defenderRealtime $x.defenderRealtime ($x.defenderRealtime -eq $base.defenderRealtime); D "$n firewall all profiles" $base.firewallAllProfiles $x.firewallAllProfiles ($x.firewallAllProfiles -eq $base.firewallAllProfiles) } }
        } else { $errs.Add('drift: guest data not available yet') }
        $maint = (Get-Content "$Root\config\maintenance.json" -Raw | ConvertFrom-Json).scheduled
        $inc = (Get-Content "$Root\config\incidents.json" -Raw | ConvertFrom-Json).incidents
        @{ data = [ordered]@{ patch = $patch; health = $health; recentAutomation = $auto; checkpoints = $cps; backups = $bk; drift = @($script:drift); scheduled = @($maint); incidents = @($inc) } } }
}

switch ($Collector) {
    'infra' { Collect-Infra } 'guests' { Collect-Guests } 'ad' { Collect-AD } 'security' { Collect-Security } 'ops' { Collect-Ops }
    'all' { Collect-Infra; Collect-Guests; Collect-AD; Collect-Security; Collect-Ops }
}
Get-ChildItem $DataDir -Filter *.json | ForEach-Object { $j = Get-Content $_.FullName -Raw | ConvertFrom-Json; "{0,-9} {1,-12} {2,6} ms  errors={3}" -f $j.collector, $j.status, $j.durationMs, @($j.errors).Count }
