# Protected Users compatibility test with the disposable account tuser01: logon tests, add to Protected Users, repeat
# the tests, then remove it (in a finally block) and test again.
# Needs tuser01 and its vault credential. Elevated PowerShell on the host; asks you to type PROTECT.
#   pwsh -NoProfile -File C:\JemLab\scripts\Test-ProtectedUsers.ps1       Log: C:\JemLab\logs\protected-users-*.log
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
New-Item -ItemType Directory -Path C:\JemLab\logs -Force | Out-Null
$log = "C:\JemLab\logs\protected-users-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
function Tests([string]$label) {
    Log "`n--- $label"
    Log ((& pwsh -NoProfile -File C:\JemLab\scripts\Test-LabLogon.ps1 -Sam tuser01 -Client WIN11-01 2>&1 | Out-String).TrimEnd())
}
$added = $false
$ErrorActionPreference = 'Stop'
try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Log "Protected Users test $(Get-Date -Format s) on $env:COMPUTERNAME (elevated: $isAdmin)"
    if (-not $isAdmin) { throw 'Not elevated.' }
    if ((Get-VM DC01).State -ne 'Running' -or (Get-VM WIN11-01).State -ne 'Running') { throw 'Both VMs must be running.' }
    if ((Read-Host 'Type PROTECT to continue') -cne 'PROTECT') { Log 'Cancelled. Nothing changed.'; return }
    $cred = Get-LabCredential 'JemLab-DomainAdmin'

    Tests 'BASELINE (before): tuser01 should pass directory auth and LogonUser type 2 and 3'
    $s = New-PSSession -VMName DC01 -Credential $cred
    try {
        $before = Invoke-Command -Session $s -ScriptBlock { @(Get-ADGroupMember 'Protected Users' | ForEach-Object SamAccountName) -join ',' }
        Log "`nProtected Users members before: [$before]"
        if ($before -match 'tuser01') { throw 'tuser01 is already in Protected Users; refusing to continue.' }
        Invoke-Command -Session $s -ScriptBlock { Add-ADGroupMember 'Protected Users' -Members tuser01 }
        $added = $true
        Log 'Added tuser01 to Protected Users.'
        Start-Sleep -Seconds 5
        Tests 'WHILE IN Protected Users (NTLM is blocked for members; Kerberos should still work for a domain client)'
        $ev = Invoke-Command -Session $s -ScriptBlock {
            $out = @()
            foreach ($l in 'Microsoft-Windows-Authentication/ProtectedUserFailures-DomainController', 'Microsoft-Windows-Authentication/ProtectedUser-Client') {
                $e = Get-WinEvent -LogName $l -MaxEvents 5 -ErrorAction SilentlyContinue
                $out += "${l}: " + $(if ($e) { ($e | ForEach-Object { "$($_.TimeCreated.ToString('s')) id=$($_.Id)" }) -join '; ' } else { '(log empty or disabled)' })
            }
            $out
        }
        Log "`nProtected-user authentication logs on DC01:"; $ev | ForEach-Object { Log $_ }
    }
    finally {
        if ($added) {
            Invoke-Command -Session $s -ScriptBlock { Remove-ADGroupMember 'Protected Users' -Members tuser01 -Confirm:$false }
            $after = Invoke-Command -Session $s -ScriptBlock { @(Get-ADGroupMember 'Protected Users' | ForEach-Object SamAccountName) -join ',' }
            Log "`nROLLBACK: removed tuser01 from Protected Users. Members now: [$after]"
        }
        Remove-PSSession $s
    }
    Tests 'AFTER ROLLBACK: should match the baseline again'
}
catch { Log "ERROR: $($_.Exception.Message)" }
Log "`nLog saved: $log"
