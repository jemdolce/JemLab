# Initialize SecretStore under the current Windows user and register the 'JemLab' vault (run once).
#
# This sets SecretStore to -Authentication None so scripts can run unattended. Things to know:
#  - Secrets are still encrypted, but there is no vault password. Microsoft's security notes for SecretManagement say
#    the key is then protected only by file system permissions.
#  - Processes running under the same Windows account can access the vault.
#  - Set-SecretStoreConfiguration configures SecretStore for the current user, not only the JemLab vault, so other
#    SecretStore secrets under this account are affected too. JemLab also becomes the default vault.
# Use it for lab credentials only.
$ErrorActionPreference = 'Stop'
if (-not (Get-Module -ListAvailable Microsoft.PowerShell.SecretStore)) {
    Install-PSResource -Name Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore -Scope CurrentUser -Repository PSGallery -TrustRepository
}
Import-Module Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore
Set-SecretStoreConfiguration -Scope CurrentUser -Authentication None -Interaction None -Confirm:$false
if (-not (Get-SecretVault -Name JemLab -ErrorAction SilentlyContinue)) {
    Register-SecretVault -Name JemLab -ModuleName Microsoft.PowerShell.SecretStore -DefaultVault
}
Get-SecretVault | Select-Object Name, ModuleName, IsDefaultVault | Format-Table
Get-SecretStoreConfiguration | Select-Object Scope, Authentication, Interaction | Format-Table
Write-Host 'Vault ready.' -ForegroundColor Green
