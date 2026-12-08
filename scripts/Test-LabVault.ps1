# Checks the vault against the inventory: is each secret present, does the user name match, does AD accept it?
# One sign-in attempt per account, so a stale secret counts toward lockout (PSO threshold is 5).
# Prints statuses only. An empty or missing inventory produces no rows.
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Continue'
Import-LabVault
"Vault: " + ((Get-SecretVault -Name JemLab -ErrorAction SilentlyContinue) -ne $null)
"Interactive session: $([Environment]::UserInteractive); user: $env:USERNAME"
foreach ($r in Get-LabInventory) {
    $status = 'OK'
    try {
        $c = Get-LabCredential $r.SecretName
        if (($c.UserName -replace '^.*\\', '') -ine $r.SamAccountName) { $status = 'MISMATCH: username in secret differs from inventory' }
        elseif (-not (Test-LabCredential $c)) { $status = 'AUTH-FAIL: AD rejected the stored credential (possible password mismatch)' }
    } catch { $status = "MISSING/ERROR: $($_.Exception.Message)" }
    "{0,-12} {1,-28} rotate={2,-5} {3}" -f $r.SamAccountName, $r.SecretName, $r.AllowRotation, $status
}
