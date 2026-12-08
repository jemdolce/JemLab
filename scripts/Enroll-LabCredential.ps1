# Adds existing account passwords to the JemLab vault. Each one is checked against AD before it is stored
# (3 tries per account; failed tries count toward account lockout). Passwords in AD are not changed.
# Accounts already in the vault are skipped unless -Force is given.
#   pwsh -NoProfile -File C:\JemLab\scripts\Enroll-LabCredential.ps1                      # Administrator and jrivera
#   pwsh -NoProfile -File C:\JemLab\scripts\Enroll-LabCredential.ps1 -Accounts jrivera,adm-mwebb
param([string[]]$Accounts = @('Administrator', 'jrivera'), [switch]$Force)
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
Import-Module Microsoft.PowerShell.SecretManagement -ErrorAction Stop
$ErrorActionPreference = 'Stop'

function Enroll-One([string]$Name) {
    $sam  = ($Name.Trim() -replace '^.*\\', '' -replace '@.*$', '').Trim()
    $secret = Get-LabSecretName $sam
    if (-not $Force -and (Get-Secret -Name $secret -Vault JemLab -ErrorAction SilentlyContinue)) {
        Write-Host "[$sam] already enrolled as '$secret' - skipped." -ForegroundColor DarkGray; return
    }
    for ($i = 1; $i -le 3; $i++) {
        $cred = Get-Credential -UserName "JEMLABAD\$sam" -Message "Enroll $sam (attempt $i of 3) - type the CURRENT password"
        if (-not $cred) { Write-Host "[$sam] cancelled." -ForegroundColor Yellow; return }
        $typed = ($cred.UserName.Trim() -replace '^.*\\', '' -replace '@.*$', '').Trim()
        if ($typed -ine $sam) { Write-Host "[$sam] username was changed to '$typed'; keeping '$sam'." -ForegroundColor Yellow }
        try {
            $ok = Test-LabCredential (New-Object pscredential($sam, $cred.Password))
        } catch {
            Write-Host "[$sam] could not test against AD: $($_.Exception.Message)" -ForegroundColor Red; return
        }
        if ($ok) {
            Set-LabCredential $secret (New-Object pscredential("JEMLABAD\$sam", $cred.Password))
            $role = if ($sam -ieq 'Administrator') { 'DomainAdmin' } elseif ($sam -like 'adm-*') { 'AdminAccount' } else { 'User' }
            Set-LabInventoryEntry -Sam $sam -Role $role -Notes 'Enrolled with existing password'
            Write-Host "[$sam] stored as '$secret' (validated against AD)." -ForegroundColor Green
            return
        }
        Write-Host "[$sam] AD rejected that password (attempt $i of 3). Try again." -ForegroundColor Yellow
    }
    Write-Host "[$sam] NOT enrolled after 3 failed attempts." -ForegroundColor Red
}

foreach ($a in $Accounts) { Enroll-One $a }
$more = Read-Host 'Enroll another account by name (blank to finish)'
while ($more.Trim()) { Enroll-One $more; $more = Read-Host 'Enroll another account by name (blank to finish)' }
Write-Host 'Done.' -ForegroundColor Green
