# Shared helpers for the JemLab credential vault (PowerShell 7, SecretManagement and SecretStore).
# Secret names:
#   JemLab-DomainAdmin            -> JEMLABAD\Administrator
#   JemLab-AdminAcct-<sam>        -> adm- accounts
#   JemLab-User-<sam>             -> fictional users
# The inventory CSV maps accounts to secret names and is created on first enrollment. It holds no passwords.
Set-StrictMode -Version Latest
$script:VaultName     = 'JemLab'
$script:InventoryPath = 'C:\JemLab\config\account-inventory.csv'
$script:DcAddress     = '192.168.77.10'
$script:NetBios       = 'JEMLABAD'
$script:InventoryColumns = 'SamAccountName', 'UserPrincipalName', 'SecretName', 'Role', 'AllowRotation', 'CreatedUtc', 'LastRotatedUtc', 'Notes'

function Import-LabVault {
    Import-Module Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore -ErrorAction Stop
}

function Get-LabSecretName([string]$Sam) {
    if ($Sam -ieq 'Administrator') { return 'JemLab-DomainAdmin' }
    if ($Sam -like 'adm-*')        { return "JemLab-AdminAcct-$Sam" }
    return "JemLab-User-$Sam"
}

function Get-LabCredential([Parameter(Mandatory)][string]$SecretName) {
    Import-LabVault
    $c = Get-Secret -Name $SecretName -Vault $script:VaultName -ErrorAction Stop
    if ($c -isnot [pscredential]) { throw "Secret '$SecretName' is not a credential." }
    return $c
}

function Set-LabCredential([Parameter(Mandatory)][string]$SecretName, [Parameter(Mandatory)][pscredential]$Credential) {
    Import-LabVault
    Set-Secret -Name $SecretName -Secret $Credential -Vault $script:VaultName -ErrorAction Stop
}

function Remove-LabCredential([Parameter(Mandatory)][string]$SecretName) {
    Import-LabVault
    Remove-Secret -Name $SecretName -Vault $script:VaultName -ErrorAction SilentlyContinue
}

# Random password returned as a SecureString.
function New-LabPassword([int]$Length = 24) {
    if ($Length -lt 16) { throw 'Length must be at least 16.' }
    $sets = @('ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!#%+-=?@^_')
    $all  = ($sets -join '').ToCharArray()
    $chars = New-Object 'char[]' $Length
    for ($i = 0; $i -lt 4; $i++) { $s = $sets[$i]; $chars[$i] = $s[[Security.Cryptography.RandomNumberGenerator]::GetInt32($s.Length)] }
    for ($i = 4; $i -lt $Length; $i++) { $chars[$i] = $all[[Security.Cryptography.RandomNumberGenerator]::GetInt32($all.Length)] }
    for ($i = $Length - 1; $i -gt 0; $i--) {   # Fisher-Yates shuffle
        $j = [Security.Cryptography.RandomNumberGenerator]::GetInt32($i + 1)
        $t = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $t
    }
    $ss = New-Object Security.SecureString
    foreach ($c in $chars) { $ss.AppendChar($c) }
    [Array]::Clear($chars, 0, $chars.Length)
    $ss.MakeReadOnly()
    return $ss
}

# Validates a credential against DC01 (Negotiate with signing and sealing).
# This shows the directory accepts the credential. It is not an interactive logon test (see Test-LabLogon.ps1).
function Test-LabCredential([Parameter(Mandatory)][pscredential]$Credential) {
    if (-not (Test-NetConnection $script:DcAddress -Port 389 -InformationLevel Quiet -WarningAction SilentlyContinue)) {
        throw "Cannot reach the domain controller at $($script:DcAddress):389."
    }
    Add-Type -AssemblyName System.DirectoryServices.AccountManagement
    $opts = [System.DirectoryServices.AccountManagement.ContextOptions]::Negotiate -bor
            [System.DirectoryServices.AccountManagement.ContextOptions]::Signing -bor
            [System.DirectoryServices.AccountManagement.ContextOptions]::Sealing
    $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext('Domain', $script:DcAddress)
    try {
        $user = $Credential.UserName -replace '^.*\\', ''
        return $ctx.ValidateCredentials($user, $Credential.GetNetworkCredential().Password, $opts)
    } finally { $ctx.Dispose() }
}

function Get-LabInventory {
    if (-not (Test-Path $script:InventoryPath)) { return @() }
    @(Import-Csv -Path $script:InventoryPath)
}

function Set-LabInventoryEntry {
    param([Parameter(Mandatory)][string]$Sam, [string]$Role, [string]$AllowRotation, [string]$LastRotatedUtc, [string]$Notes)
    New-Item -ItemType Directory -Path (Split-Path $script:InventoryPath) -Force | Out-Null
    $rows = @(Get-LabInventory)
    $row = $rows | Where-Object SamAccountName -ieq $Sam | Select-Object -First 1
    if (-not $row) {
        $row = [pscustomobject]@{ SamAccountName = $Sam; UserPrincipalName = "$Sam@ad.jemlab.test"; SecretName = (Get-LabSecretName $Sam)
            Role = ''; AllowRotation = 'False'; CreatedUtc = (Get-Date).ToUniversalTime().ToString('s'); LastRotatedUtc = ''; Notes = '' }
        $rows += $row
    }
    if ($PSBoundParameters.ContainsKey('Role'))           { $row.Role = $Role }
    if ($PSBoundParameters.ContainsKey('AllowRotation'))  { $row.AllowRotation = $AllowRotation }
    if ($PSBoundParameters.ContainsKey('LastRotatedUtc')) { $row.LastRotatedUtc = $LastRotatedUtc }
    if ($PSBoundParameters.ContainsKey('Notes'))          { $row.Notes = $Notes }
    $rows | Select-Object $script:InventoryColumns | Export-Csv -Path $script:InventoryPath -NoTypeInformation
}

function New-LabAdminSession {
    $cred = Get-LabCredential 'JemLab-DomainAdmin'
    New-PSSession -VMName DC01 -Credential $cred -ErrorAction Stop
}


# Lock for the health check, Pester tests and Command Center collectors: overlapping PowerShell Direct sessions caused
# transient secure-channel and authentication errors. Other scripts do not take the lock.
# Named machine-wide mutex; a lock abandoned by a crashed script is taken over.
function Enter-LabLock([int]$TimeoutMinutes = 15, [string]$Owner = $MyInvocation.PSCommandPath) {
    $script:LabMutex = New-Object System.Threading.Mutex($false, 'Global\JemLab-Automation')
    try { $got = $script:LabMutex.WaitOne([TimeSpan]::FromMinutes($TimeoutMinutes)) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    if (-not $got) { throw "Another JemLab automation job has held the lab lock for over $TimeoutMinutes minutes; not starting ($Owner)." }
    $script:LabLockHeld = $true
}
function Exit-LabLock {
    if ($script:LabLockHeld) { try { $script:LabMutex.ReleaseMutex() } catch { }; $script:LabLockHeld = $false }
    if ($script:LabMutex) { $script:LabMutex.Dispose(); $script:LabMutex = $null }
}
Export-ModuleMember -Function *-Lab*

