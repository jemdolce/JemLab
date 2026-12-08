# Builds an HTML activity report from the Security logs of DC01 and DC02: sign-ins, failures, lockouts, password
# changes, account and group changes, and a snapshot of account risks. The report is saved on the host and contains
# account names, so treat it as sensitive.
# Needs the vault credential.
#   pwsh -NoProfile -File C:\JemLab\scripts\Get-LabActivityReport.ps1 [-Hours 72] [-Open]
param([int]$Hours = 72, [switch]$Open)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -Hours $Hours @(if ($Open) { '-Open' }); return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$adm = Get-LabCredential 'JemLab-DomainAdmin'
New-Item -ItemType Directory -Path C:\JemLab\reports -Force | Out-Null
$out = "C:\JemLab\reports\activity-$(Get-Date -Format 'yyyyMMdd-HHmmss').html"

$collect = {
    param($hours)
    $since = (Get-Date).AddHours(-$hours)
    $ids = 4624, 4625, 4768, 4771, 4740, 4720, 4722, 4723, 4724, 4725, 4726, 4738, 4728, 4729, 4732, 4733, 4756, 4757, 4767
    Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = $ids; StartTime = $since } -ErrorAction SilentlyContinue | ForEach-Object {
        $x = [xml]$_.ToXml(); $d = @{}
        foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
        [pscustomobject]@{
            Time = $_.TimeCreated.ToUniversalTime().ToString('o'); Id = $_.Id; Dc = $env:COMPUTERNAME
            User = $d.TargetUserName; Domain = $d.TargetDomainName; Subject = $d.SubjectUserName
            LogonType = $d.LogonType; Status = $(if ($d.Status) { $d.Status } elseif ($d.FailureCode) { $d.FailureCode } else { $d.ResultCode })
            Ip = ($d.IpAddress -replace '^::ffff:', ''); Workstation = $d.WorkstationName; Member = $d.MemberName; Group = $d.TargetUserName
        }
    }
}
$events = @()
foreach ($dc in 'DC01', 'DC02') { $events += Invoke-Command -VMName $dc -Credential $adm -ScriptBlock $collect -ArgumentList $Hours }
$events = $events | Where-Object { $_.User -notmatch '\$$' -and $_.User -notmatch '^(ANONYMOUS LOGON|DWM-|UMFD-|-)$' -or $_.Id -in 4728, 4729, 4732, 4733, 4756, 4757 }

$snap = Invoke-Command -VMName DC01 -Credential $adm -ScriptBlock {
    $u = Get-ADUser -Filter * -Properties Enabled, LockedOut, PasswordLastSet, LastLogonDate, PasswordNeverExpires, MemberOf, Department, AdminCount
    [pscustomobject]@{
        Users = @($u | Select-Object SamAccountName, Enabled, LockedOut, PasswordLastSet, LastLogonDate, PasswordNeverExpires, Department, AdminCount)
        Protected = @(Get-ADGroupMember 'Protected Users' | ForEach-Object SamAccountName)
        DomainAdmins = @(Get-ADGroupMember 'Domain Admins' -Recursive | ForEach-Object SamAccountName)
        Dcs = @(Get-ADDomainController -Filter * | ForEach-Object { "$($_.Name) ($($_.IPv4Address))" })
        Repl = (repadmin /replsummary | Select-String 'DC0\d' | ForEach-Object { $_.ToString().Trim() })
    }
}

function Enc([string]$s) { [System.Net.WebUtility]::HtmlEncode([string]$s) }
function Local([string]$iso) { ([datetime]::Parse($iso, $null, 'RoundtripKind')).ToLocalTime() }
$codes = @{ '0xc000006a' = 'wrong password'; '0xc000006d' = 'bad logon (credentials or NTLM blocked)'; '0xc0000064' = 'unknown user'; '0xc0000234' = 'account locked'; '0xc000015b' = 'logon type not granted (deny rule)'
            '0xc0000224' = 'must change password'; '0xc0000072' = 'account disabled'; '0xc0000071' = 'password expired'; '0x18' = 'wrong password (Kerberos)'; '0x12' = 'account locked/disabled'; '0x17' = 'password expired'; '0x6' = 'unknown user' }
function Why($s) { $k = ([string]$s).ToLower(); if ($codes[$k]) { $codes[$k] } else { $s } }

# Security logs are local to each domain controller and are not replicated, so both are read. 4624 and 4625 are kept
# per DC. For other event IDs, entries with the same second, ID, user and member are treated as one action. This is
# approximate: one action logged more than a second apart on the two DCs is counted twice.
$dedupe = $events | Sort-Object Time | Group-Object { if ($_.Id -in 4624, 4625) { "$($_.Dc)|$($_.Time)|$($_.Id)|$($_.User)|$($_.LogonType)" } else { "$($_.Time.Substring(0,19))|$($_.Id)|$($_.User)|$($_.Member)" } } | ForEach-Object { $_.Group[0] }
# Drop Windows session accounts and the failed entries PowerShell Direct leaves while it negotiates a session
$probe = @($dedupe | Where-Object { $_.User -match 'PSDirectVMLegacy' }).Count
$dedupe = $dedupe | Where-Object { $_.User -notmatch 'PSDirectVMLegacy|^(DWM|UMFD)-\d+$' }
$logons = $dedupe | Where-Object { $_.Id -eq 4624 -and $_.LogonType -in '2', '3', '10', '11' -and $_.User -notmatch '^$' }
$fails = $dedupe | Where-Object { $_.Id -in 4625, 4771 }
$locks = $dedupe | Where-Object { $_.Id -eq 4740 }
$pw = $dedupe | Where-Object { $_.Id -in 4723, 4724 }
$accts = $dedupe | Where-Object { $_.Id -in 4720, 4722, 4725, 4726, 4738, 4767 }
$grp = $dedupe | Where-Object { $_.Id -in 4728, 4729, 4732, 4733, 4756, 4757 }
$tgt = @{ 4720 = 'created'; 4722 = 'enabled'; 4725 = 'disabled'; 4726 = 'deleted'; 4738 = 'changed'; 4767 = 'unlocked' }

$failBy = $fails | Group-Object User | Sort-Object Count -Descending
$logBy = $logons | Group-Object User | Sort-Object Count -Descending
$hours24 = 0..($Hours - 1) | ForEach-Object { $h = (Get-Date).AddHours(-$_).Date.AddHours((Get-Date).AddHours(-$_).Hour); $h } | Sort-Object -Unique
$byHour = @{}; foreach ($l in $logons) { $k = (Local $l.Time).ToString('yyyy-MM-dd HH'); $byHour[$k] = 1 + [int]$byHour[$k] }
$fHour = @{}; foreach ($l in $fails) { $k = (Local $l.Time).ToString('yyyy-MM-dd HH'); $fHour[$k] = 1 + [int]$fHour[$k] }
$max = [math]::Max(1, (($byHour.Values + $fHour.Values) | Measure-Object -Maximum).Maximum)
$bars = ''; $i = 0
foreach ($h in $hours24) {
    $k = $h.ToString('yyyy-MM-dd HH'); $ok = [int]$byHour[$k]; $bad = [int]$fHour[$k]; $x = 8 + $i * 12
    $hO = [math]::Round(70 * $ok / $max); $hB = [math]::Round(70 * $bad / $max)
    $bars += "<rect x='$x' y='$(80 - $hO)' width='5' height='$hO' fill='var(--ok)'><title>$k : $ok successful logons</title></rect>"
    $bars += "<rect x='$($x + 5)' y='$(80 - $hB)' width='5' height='$hB' fill='var(--bad)'><title>$k : $bad failures</title></rect>"
    $i++
}
$svgW = 16 + $hours24.Count * 12

$ri = @(); $pending = @()
foreach ($u in $snap.Users) {
    $why = @()
    if ($u.SamAccountName -in 'Guest', 'krbtgt') { continue }                 # built-in, disabled by design
    if ($u.SamAccountName -eq 'Administrator') {
        $ri += [pscustomobject]@{ User = 'Administrator'; Dept = 'built-in'; Issue = 'INFO: password never expires and not in Protected Users by design (recovery and automation account)' }; continue
    }
    if (-not $u.Enabled) { $why += 'disabled' }
    if ($u.LockedOut) { $why += 'LOCKED OUT' }
    if ($u.PasswordNeverExpires) { $why += 'password never expires' }
    if ($u.SamAccountName -in $snap.DomainAdmins -and $u.SamAccountName -notin $snap.Protected) { $why += 'privileged, not in Protected Users' }
    if ($u.SamAccountName -like 'adm-*' -and $u.SamAccountName -notin $snap.Protected) { $why += 'admin account not protected' }
    if ($u.Enabled -and -not $u.PasswordLastSet) { $pending += $u.SamAccountName }
    if ($why) { $ri += [pscustomobject]@{ User = $u.SamAccountName; Dept = $u.Department; Issue = ($why -join '; ') } }
}
if ($pending.Count) { $ri += [pscustomobject]@{ User = "$($pending.Count) standard users"; Dept = 'various'; Issue = "INFO: have not completed the forced first-logon password change ($($pending -join ', '))" } }
$enabled = @($snap.Users | Where-Object Enabled).Count

function Table($rows, $cols) {
    if (-not $rows) { return "<p class='none'>None in this period.</p>" }
    $h = '<table><thead><tr>' + (($cols | ForEach-Object { "<th>$(Enc $_.N)</th>" }) -join '') + '</tr></thead><tbody>'
    foreach ($r in $rows) { $h += '<tr>' + (($cols | ForEach-Object { "<td>$(Enc (& $_.V $r))</td>" }) -join '') + '</tr>' }
    $h + '</tbody></table>'
}
$tm = { param($r) (Local $r.Time).ToString('MM-dd HH:mm:ss') }
$lt = @{ '2' = 'console'; '3' = 'network'; '10' = 'remote desktop'; '11' = 'cached' }
$tLog = Table ($logons | Sort-Object Time -Descending | Select-Object -First 40) @(
    @{N = 'Time'; V = $tm }, @{N = 'User'; V = { param($r) $r.User } }, @{N = 'Type'; V = { param($r) $lt[$r.LogonType] } }, @{N = 'From'; V = { param($r) if ($r.Ip -and $r.Ip -ne '-') { $r.Ip } else { $r.Workstation } } }, @{N = 'DC'; V = { param($r) $r.Dc } })
$tFail = Table ($fails | Sort-Object Time -Descending | Select-Object -First 40) @(
    @{N = 'Time'; V = $tm }, @{N = 'User'; V = { param($r) $r.User } }, @{N = 'Event'; V = { param($r) if ($r.Id -eq 4771) { 'Kerberos preauth failed' } else { 'Logon failed' } } }, @{N = 'Reason'; V = { param($r) Why $r.Status } }, @{N = 'From'; V = { param($r) $(if ($r.Ip -and $r.Ip -ne '-') { $r.Ip } else { $r.Workstation }) } })
$tLock = Table ($locks | Sort-Object Time -Descending) @(@{N = 'Time'; V = $tm }, @{N = 'Account'; V = { param($r) $r.User } }, @{N = 'Source machine'; V = { param($r) $r.Subject } })
$tPw = Table ($pw | Sort-Object Time -Descending) @(@{N = 'Time'; V = $tm }, @{N = 'Account'; V = { param($r) $r.User } }, @{N = 'Action'; V = { param($r) if ($r.Id -eq 4724) { 'password reset' } else { 'password change' } } }, @{N = 'By'; V = { param($r) $r.Subject } })
$tAcc = Table ($accts | Sort-Object Time -Descending) @(@{N = 'Time'; V = $tm }, @{N = 'Account'; V = { param($r) $r.User } }, @{N = 'Change'; V = { param($r) $tgt[[int]$r.Id] } }, @{N = 'By'; V = { param($r) $r.Subject } })
$tGrp = Table ($grp | Sort-Object Time -Descending) @(@{N = 'Time'; V = $tm }, @{N = 'Group'; V = { param($r) $r.Group } }, @{N = 'Change'; V = { param($r) if ($r.Id -in 4729, 4733, 4757) { 'member removed' } else { 'member added' } } }, @{N = 'Member'; V = { param($r) (($r.Member -split ',')[0] -replace '^CN=') } }, @{N = 'By'; V = { param($r) $r.Subject } })
$tFailBy = Table ($failBy | Select-Object -First 8) @(@{N = 'Account'; V = { param($r) $r.Name } }, @{N = 'Failures'; V = { param($r) $r.Count } })
$tLogBy = Table ($logBy | Select-Object -First 8) @(@{N = 'Account'; V = { param($r) $r.Name } }, @{N = 'Logons'; V = { param($r) $r.Count } })
$tRisk = Table $ri @(@{N = 'Account'; V = { param($r) $r.User } }, @{N = 'Department'; V = { param($r) $r.Dept } }, @{N = 'Finding'; V = { param($r) $r.Issue } })

$gen = Get-Date -Format 'yyyy-MM-dd HH:mm'
$html = @"
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>JemLab Identity Activity Report</title>
<style>
:root{--bg:#f6f7f9;--card:#fff;--ink:#1c2430;--mute:#5d6b7c;--line:#e3e7ed;--ok:#2f8f5b;--bad:#c8453b;--warn:#c98a1b;--accent:#2d5fa8}
@media (prefers-color-scheme:dark){:root{--bg:#12161c;--card:#1b212a;--ink:#e6eaf0;--mute:#93a0b1;--line:#2a323e;--ok:#4fc08a;--bad:#ee7a70;--warn:#e0b04c;--accent:#6ea0ec}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.5 system-ui,Segoe UI,sans-serif}
main{max-width:1100px;margin:0 auto;padding:24px 16px 48px}h1{font-size:22px;margin:0}h2{font-size:16px;margin:0 0 10px}
.sub{color:var(--mute);margin:4px 0 20px}.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin-bottom:16px}
.tile,.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px}.card{margin-bottom:16px;overflow-x:auto}
.n{font-size:26px;font-weight:650}.l{color:var(--mute);font-size:12px}.bad{color:var(--bad)}.ok{color:var(--ok)}.warn{color:var(--warn)}
table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:6px 10px;border-bottom:1px solid var(--line);vertical-align:top}td:first-child{white-space:nowrap}th{color:var(--mute);font-weight:600;font-size:12px}
.none{color:var(--mute);margin:0}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:16px}.note{color:var(--mute);font-size:12px}
svg{width:100%;height:auto;max-height:120px}
</style></head><body><main>
<h1>JemLab identity activity report</h1>
<p class="sub">Domain ad.jemlab.test &middot; last $Hours hours &middot; generated $gen &middot; source: Security logs on $(Enc ($snap.Dcs -join ', '))</p>
<div class="tiles">
<div class="tile"><div class="n ok">$(@($logons).Count)</div><div class="l">successful sign-ins</div></div>
<div class="tile"><div class="n $(if (@($fails).Count) { 'bad' })">$(@($fails).Count)</div><div class="l">failed sign-ins</div></div>
<div class="tile"><div class="n $(if (@($locks).Count) { 'bad' })">$(@($locks).Count)</div><div class="l">account lockouts</div></div>
<div class="tile"><div class="n">$(@($pw).Count)</div><div class="l">password changes / resets</div></div>
<div class="tile"><div class="n">$(@($grp).Count)</div><div class="l">group membership changes</div></div>
<div class="tile"><div class="n">$enabled</div><div class="l">enabled accounts</div></div>
<div class="tile"><div class="n ok">$($snap.Protected.Count)</div><div class="l">Protected Users members</div></div>
</div>
<div class="card"><h2>Sign-ins per hour</h2>
<svg viewBox="0 0 $svgW 92" role="img" aria-label="Sign-ins per hour: green successful, red failed"><line x1="0" y1="80" x2="$svgW" y2="80" stroke="var(--line)"/>$bars</svg>
<p class="note"><span class="ok">&#9632;</span> successful &nbsp; <span class="bad">&#9632;</span> failed. Hover a bar for the hour and count.</p></div>
<div class="card"><h2>Account risk snapshot</h2>$tRisk
<p class="note">Domain Admins (recursive): $(Enc ($snap.DomainAdmins -join ', ')) &middot; Protected Users: $(Enc ($snap.Protected -join ', ')) &middot; Replication: $(Enc ($snap.Repl -join ' | '))</p></div>
<div class="grid"><div class="card"><h2>Most failed sign-ins</h2>$tFailBy</div><div class="card"><h2>Most active accounts</h2>$tLogBy</div></div>
<div class="card"><h2>Failed sign-ins</h2>$tFail</div>
<div class="card"><h2>Account lockouts</h2>$tLock</div>
<div class="card"><h2>Password changes and resets</h2>$tPw</div>
<div class="card"><h2>Account changes</h2>$tAcc</div>
<div class="card"><h2>Group membership changes</h2>$tGrp</div>
<div class="card"><h2>Recent successful sign-ins (latest 40)</h2>$tLog</div>
<p class="note">Excluded as noise: $probe PowerShell Direct session probes (failed pre-logon negotiation entries) and Windows session accounts (DWM, UMFD). Sign-in rows from automation as Administrator are real sessions.</p>
<p class="note">Generated by scripts\Get-LabActivityReport.ps1 from audit events 4624, 4625, 4768, 4771, 4740, 4720-4726, 4738, 4767, 4728/4729, 4732/4733, 4756/4757. Times are host local time.</p>
</main></body></html>
"@
Set-Content -Path $out -Value $html -Encoding UTF8
"Report: $out  (sign-ins $(@($logons).Count), failures $(@($fails).Count), lockouts $(@($locks).Count), password changes $(@($pw).Count), group changes $(@($grp).Count), risk findings $(@($ri).Count))"
if ($Open) { Start-Process $out }
