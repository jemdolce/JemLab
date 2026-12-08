# Tests read and write on every FS01 share from WIN11-01 for each test user and compares the result with the design.
# Write tests create a temporary file and delete it.
# Limitation: net use receives the password as a command-line argument, so it can be seen by process listing or
# command-line auditing on WIN11-01 while it runs. Use it with lab test accounts only.
# Needs the vault credentials for the domain admin and each user listed in -Users.
#   pwsh -NoProfile -File C:\JemLab\scripts\Test-ShareAccess.ps1
param([string[]]$Users = @('jrivera', 'thr01', 'texec01'))
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$adm = Get-LabCredential 'JemLab-DomainAdmin'
$shares = 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Shared'
# Expected design: R = read only, RW = read/write, - = denied
$expected = @{
    jrivera = @{ IT = 'RW'; HR = '-'; Finance = '-'; Sales = '-'; Engineering = '-'; Shared = 'RW' }
    thr01   = @{ IT = '-'; HR = 'RW'; Finance = '-'; Sales = '-'; Engineering = '-'; Shared = 'RW' }
    texec01 = @{ IT = '-'; HR = '-'; Finance = 'R'; Sales = 'R'; Engineering = '-'; Shared = 'RW' }
}
$fail = 0
foreach ($u in $Users) {
    $cred = Get-LabCredential (Get-LabSecretName $u)
    $res = Invoke-Command -VMName WIN11-01 -Credential $adm -ArgumentList $cred, $shares -ScriptBlock {
        param($c, $shares)
        $n = $c.GetNetworkCredential()
        $host_ = 'FS01.ad.jemlab.test'
        net use "\\$host_\IPC`$" /delete 2>&1 | Out-Null
        net use "\\$host_\IPC`$" /user:JEMLABAD\$($n.UserName) $n.Password 2>&1 | Out-Null
        foreach ($s in $shares) {
            $p = "\\$host_\$s"
            $r = try { $null = Get-ChildItem $p -ErrorAction Stop; $true } catch { $false }
            $w = try { $f = "$p\_t$(Get-Random).tmp"; Set-Content $f 'x' -ErrorAction Stop; Remove-Item $f -ErrorAction SilentlyContinue; $true } catch { $false }
            [pscustomobject]@{ Share = $s; Read = $r; Write = $w }
        }
        net use "\\$host_\IPC`$" /delete 2>&1 | Out-Null
    }
    "`n== $u"
    foreach ($r in $res) {
        $got = if ($r.Read -and $r.Write) { 'RW' } elseif ($r.Read) { 'R' } else { '-' }
        $exp = $expected[$u][$r.Share]
        $ok = $got -eq $exp; if (-not $ok) { $fail++ }
        '{0,-12} got {1,-3} expected {2,-3} {3}' -f $r.Share, $got, $exp, $(if ($ok) { 'PASS' } else { 'FAIL' })
    }
}
"`nResult: $(if ($fail) { "$fail MISMATCH(ES)" } else { 'all as designed' })"
