# Builds the FS01 file server: File Server role, six shares and AGDLP NTFS permissions. Re-runnable, but it replaces
# the NTFS ACL on each share folder. Needs the vault credential and C:\JemLab\logs.
#   pwsh -NoProfile -File C:\JemLab\scripts\Build-FileServer.ps1
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath; return }
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$log = "C:\JemLab\logs\build-fileserver-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
Start-Transcript -Path $log | Out-Null
$cred = Get-LabCredential 'JemLab-DomainAdmin'
$shares = 'IT', 'HR', 'Finance', 'Sales', 'Engineering', 'Shared'

Invoke-Command -VMName FS01 -Credential $cred -ArgumentList (, $shares) -ScriptBlock {
    param($shares)
    $ErrorActionPreference = 'Stop'
    Install-WindowsFeature FS-FileServer -IncludeManagementTools | Select-Object Success, RestartNeeded | Format-Table | Out-String
    New-Item -ItemType Directory -Path C:\Shares -Force | Out-Null
    foreach ($s in $shares) {
        $path = "C:\Shares\$s"
        New-Item -ItemType Directory -Path $path -Force | Out-Null
        # NTFS: inheritance off; only SYSTEM, Administrators and the two domain-local groups
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        $inh = 'ContainerInherit,ObjectInherit'
        $rules = @(
            @('NT AUTHORITY\SYSTEM', 'FullControl'),
            @('BUILTIN\Administrators', 'FullControl'),
            @("JEMLABAD\DL-FS-$s-RW", 'Modify'),
            @("JEMLABAD\DL-FS-$s-RO", 'ReadAndExecute'))
        foreach ($r in $rules) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($r[0], $r[1], $inh, 'None', 'Allow')))
        }
        Set-Acl -Path $path -AclObject $acl
        # Share permission is broad on purpose; NTFS does the restricting. Access-based enumeration and encryption on.
        if (-not (Get-SmbShare -Name $s -ErrorAction SilentlyContinue)) {
            New-SmbShare -Name $s -Path $path -FullAccess 'NT AUTHORITY\Authenticated Users' -FolderEnumerationMode AccessBased -EncryptData $true | Out-Null
        } else {
            Set-SmbShare -Name $s -FolderEnumerationMode AccessBased -EncryptData $true -Force
        }
    }
    Get-SmbShare | Where-Object { $_.Name -in $shares } | Select-Object Name, Path, FolderEnumerationMode, EncryptData | Format-Table | Out-String
    foreach ($s in $shares) { "--- C:\Shares\$s"; (Get-Acl "C:\Shares\$s").Access | Select-Object IdentityReference, FileSystemRights, IsInherited | Format-Table | Out-String }
}
Write-Host "Log: $log"
Stop-Transcript | Out-Null
